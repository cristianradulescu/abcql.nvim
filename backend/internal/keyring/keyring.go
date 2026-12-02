// Package keyring looks up and stores passwords in the freedesktop Secret
// Service (GNOME Keyring, KDE Wallet, KeePassXC, ...) over D-Bus, the way
// libsecret's secret-tool does, so items created by either are found by the
// other: an item is identified by exactly the attributes "service" and
// "account", and new items go to the "default" collection.
//
// Secrets travel encrypted (dh-ietf1024-sha256-aes128-cbc-pkcs7), falling
// back to a plain session only when the service doesn't support it. A locked
// collection or item is unlocked through the service's prompt.
package keyring

import (
	"context"
	"errors"
	"fmt"
	"math/big"
	"slices"
	"time"

	"github.com/godbus/dbus/v5"
)

// Secret Service names (https://specifications.freedesktop.org/secret-service/).
const (
	serviceName      = "org.freedesktop.secrets"
	servicePath      = dbus.ObjectPath("/org/freedesktop/secrets")
	serviceIface     = "org.freedesktop.Secret.Service"
	collectionIface  = "org.freedesktop.Secret.Collection"
	itemIface        = "org.freedesktop.Secret.Item"
	sessionIface     = "org.freedesktop.Secret.Session"
	promptIface      = "org.freedesktop.Secret.Prompt"
	defaultAlias     = "default"
	noPrompt         = dbus.ObjectPath("/")
	errNotSupported  = "org.freedesktop.DBus.Error.NotSupported"
	defaultCollLabel = "Default keyring"
)

// dismissTimeout bounds the calls made after the operation's own context
// ended: dismissing a prompt and closing a session.
const dismissTimeout = 2 * time.Second

// Provider names the keyring this package talks to.
const Provider = "secret-service"

// ErrNotFound is returned by Lookup when no item has the attributes.
var ErrNotFound = errors.New("secret not found")

// ErrDismissed is returned when the user dismissed the unlock prompt.
var ErrDismissed = errors.New("keyring unlock prompt was dismissed")

// secretValue is the Secret struct of the API: (oayays).
type secretValue struct {
	Session     dbus.ObjectPath
	Parameters  []byte
	Value       []byte
	ContentType string
}

// Client is a connection to a Secret Service.
type Client struct {
	conn *dbus.Conn
	// noDH skips the encrypted session (tests of the plain fallback).
	noDH bool
}

// NewClient uses an established, authenticated bus connection.
func NewClient(conn *dbus.Conn) *Client {
	return &Client{conn: conn}
}

// Connect opens a private connection to the session bus. It never launches a
// bus: without DBUS_SESSION_BUS_ADDRESS or $XDG_RUNTIME_DIR/bus it fails.
func Connect(ctx context.Context) (*Client, error) {
	type result struct {
		conn *dbus.Conn
		err  error
	}
	done := make(chan result, 1)
	go func() {
		conn, err := dbus.SessionBusPrivateNoAutoStartup()
		if err == nil {
			if err = conn.Auth(nil); err == nil {
				err = conn.Hello()
			}
			if err != nil {
				conn.Close()
			}
		}
		done <- result{conn, err}
	}()
	select {
	case r := <-done:
		if r.err != nil {
			return nil, fmt.Errorf("no D-Bus session bus: %w", r.err)
		}
		return NewClient(r.conn), nil
	case <-ctx.Done():
		go func() {
			if r := <-done; r.conn != nil {
				r.conn.Close()
			}
		}()
		return nil, ctx.Err()
	}
}

// Close closes the bus connection, which also ends any open session.
func (c *Client) Close() error {
	return c.conn.Close()
}

// Available reports whether a Secret Service runs on the bus, or can be
// started by it; reason says why not.
func (c *Client) Available(ctx context.Context) (bool, string, error) {
	bus := c.conn.BusObject()
	var owned bool
	if err := bus.CallWithContext(ctx, "org.freedesktop.DBus.NameHasOwner", 0, serviceName).Store(&owned); err != nil {
		return false, "", err
	}
	if owned {
		return true, "", nil
	}
	var activatable []string
	if err := bus.CallWithContext(ctx, "org.freedesktop.DBus.ListActivatableNames", 0).Store(&activatable); err != nil {
		return false, "", err
	}
	if slices.Contains(activatable, serviceName) {
		return true, "", nil
	}
	return false, "no Secret Service on the session bus", nil
}

// Lookup returns the secret of the item with exactly these attributes (the
// first one, when several match), unlocking it if needed. It returns
// ErrNotFound when there is none.
func (c *Client) Lookup(ctx context.Context, service, account string) ([]byte, error) {
	var unlocked, locked []dbus.ObjectPath
	call := c.service().CallWithContext(ctx, serviceIface+".SearchItems", 0, attributes(service, account))
	if err := call.Store(&unlocked, &locked); err != nil {
		return nil, fmt.Errorf("searching the keyring failed: %w", err)
	}
	var item dbus.ObjectPath
	switch {
	case len(unlocked) > 0:
		item = unlocked[0]
	case len(locked) > 0:
		item = locked[0]
		if err := c.unlock(ctx, item); err != nil {
			return nil, err
		}
	default:
		return nil, ErrNotFound
	}

	sess, err := c.openSession(ctx)
	if err != nil {
		return nil, err
	}
	defer c.closeSession(sess)

	var secret secretValue
	if err := c.conn.Object(serviceName, item).CallWithContext(ctx, itemIface+".GetSecret", 0, sess.path).Store(&secret); err != nil {
		return nil, fmt.Errorf("reading the secret failed: %w", err)
	}
	return sess.unwrap(secret)
}

// Store saves value in the default collection under these attributes,
// replacing an item that has the same ones. The collection is created (with
// the "default" alias) when there is none, and unlocked when locked.
func (c *Client) Store(ctx context.Context, service, account, label string, value []byte) error {
	coll, err := c.defaultCollection(ctx)
	if err != nil {
		return err
	}
	locked, err := c.locked(ctx, coll, collectionIface)
	if err != nil {
		return fmt.Errorf("reading the keyring collection failed: %w", err)
	}
	if locked {
		if err := c.unlock(ctx, coll); err != nil {
			return err
		}
	}

	sess, err := c.openSession(ctx)
	if err != nil {
		return err
	}
	defer c.closeSession(sess)

	secret, err := sess.wrap(value)
	if err != nil {
		return err
	}
	props := map[string]dbus.Variant{
		itemIface + ".Label":      dbus.MakeVariant(label),
		itemIface + ".Attributes": dbus.MakeVariant(attributes(service, account)),
	}
	var item, prompt dbus.ObjectPath
	call := c.conn.Object(serviceName, coll).CallWithContext(ctx, collectionIface+".CreateItem", 0, props, secret, true)
	if err := call.Store(&item, &prompt); err != nil {
		return fmt.Errorf("storing the secret failed: %w", err)
	}
	if prompt != noPrompt {
		if _, err := c.prompt(ctx, prompt); err != nil {
			return err
		}
	}
	return nil
}

func attributes(service, account string) map[string]string {
	return map[string]string{"service": service, "account": account}
}

func (c *Client) service() dbus.BusObject {
	return c.conn.Object(serviceName, servicePath)
}

// locked reads the Locked property of a collection or item.
func (c *Client) locked(ctx context.Context, path dbus.ObjectPath, iface string) (bool, error) {
	var v dbus.Variant
	call := c.conn.Object(serviceName, path).CallWithContext(ctx, "org.freedesktop.DBus.Properties.Get", 0, iface, "Locked")
	if err := call.Store(&v); err != nil {
		return false, err
	}
	locked, ok := v.Value().(bool)
	if !ok {
		return false, fmt.Errorf("Locked is %s, not a boolean", v.Signature())
	}
	return locked, nil
}

// defaultCollection resolves the "default" alias, creating the collection
// (as libsecret does) when nothing has the alias yet.
func (c *Client) defaultCollection(ctx context.Context) (dbus.ObjectPath, error) {
	var coll dbus.ObjectPath
	if err := c.service().CallWithContext(ctx, serviceIface+".ReadAlias", 0, defaultAlias).Store(&coll); err != nil {
		return "", fmt.Errorf("finding the default keyring failed: %w", err)
	}
	if coll != noPrompt && coll != "" {
		return coll, nil
	}
	props := map[string]dbus.Variant{collectionIface + ".Label": dbus.MakeVariant(defaultCollLabel)}
	var prompt dbus.ObjectPath
	if err := c.service().CallWithContext(ctx, serviceIface+".CreateCollection", 0, props, defaultAlias).Store(&coll, &prompt); err != nil {
		return "", fmt.Errorf("creating the default keyring failed: %w", err)
	}
	if prompt != noPrompt {
		result, err := c.prompt(ctx, prompt)
		if err != nil {
			return "", err
		}
		path, ok := result.Value().(dbus.ObjectPath)
		if !ok || path == noPrompt {
			return "", errors.New("creating the default keyring failed: no collection was created")
		}
		coll = path
	}
	return coll, nil
}

// unlock unlocks one collection or item, following the prompt if the service
// asks for one.
func (c *Client) unlock(ctx context.Context, path dbus.ObjectPath) error {
	var unlocked []dbus.ObjectPath
	var prompt dbus.ObjectPath
	if err := c.service().CallWithContext(ctx, serviceIface+".Unlock", 0, []dbus.ObjectPath{path}).Store(&unlocked, &prompt); err != nil {
		return fmt.Errorf("unlocking the keyring failed: %w", err)
	}
	if prompt != noPrompt {
		result, err := c.prompt(ctx, prompt)
		if err != nil {
			return err
		}
		paths, _ := result.Value().([]dbus.ObjectPath)
		unlocked = append(unlocked, paths...)
	}
	if !slices.Contains(unlocked, path) {
		return errors.New("the keyring is locked")
	}
	return nil
}

// prompt shows a Secret Service prompt and waits for its Completed signal.
// When ctx ends first the prompt is dismissed, so its dialog doesn't stay.
func (c *Client) prompt(ctx context.Context, path dbus.ObjectPath) (dbus.Variant, error) {
	signals := make(chan *dbus.Signal, 8)
	c.conn.Signal(signals)
	defer c.conn.RemoveSignal(signals)
	match := []dbus.MatchOption{
		dbus.WithMatchObjectPath(path),
		dbus.WithMatchInterface(promptIface),
		dbus.WithMatchMember("Completed"),
	}
	if err := c.conn.AddMatchSignalContext(ctx, match...); err != nil {
		return dbus.Variant{}, fmt.Errorf("waiting for the keyring prompt failed: %w", err)
	}
	defer c.conn.RemoveMatchSignal(match...)

	obj := c.conn.Object(serviceName, path)
	if err := obj.CallWithContext(ctx, promptIface+".Prompt", 0, "").Err; err != nil {
		return dbus.Variant{}, fmt.Errorf("showing the keyring prompt failed: %w", err)
	}
	for {
		select {
		case sig := <-signals:
			if sig == nil || sig.Path != path || sig.Name != promptIface+".Completed" || len(sig.Body) < 2 {
				continue
			}
			if dismissed, _ := sig.Body[0].(bool); dismissed {
				return dbus.Variant{}, ErrDismissed
			}
			result, _ := sig.Body[1].(dbus.Variant)
			return result, nil
		case <-ctx.Done():
			dismissCtx, cancel := context.WithTimeout(context.Background(), dismissTimeout)
			obj.CallWithContext(dismissCtx, promptIface+".Dismiss", 0)
			cancel()
			return dbus.Variant{}, ctx.Err()
		}
	}
}

// openSession negotiates an encrypted session, or a plain one when the service
// doesn't support encryption.
func (c *Client) openSession(ctx context.Context) (*session, error) {
	if !c.noDH {
		sess, err := c.openDHSession(ctx)
		var dbusErr dbus.Error
		if err == nil || !errors.As(err, &dbusErr) || dbusErr.Name != errNotSupported {
			return sess, err
		}
	}
	var output dbus.Variant
	var path dbus.ObjectPath
	call := c.service().CallWithContext(ctx, serviceIface+".OpenSession", 0, algorithmPlain, dbus.MakeVariant(""))
	if err := call.Store(&output, &path); err != nil {
		return nil, fmt.Errorf("opening a keyring session failed: %w", err)
	}
	return &session{path: path}, nil
}

func (c *Client) openDHSession(ctx context.Context) (*session, error) {
	keys, err := newDHKeypair()
	if err != nil {
		return nil, err
	}
	var output dbus.Variant
	var path dbus.ObjectPath
	call := c.service().CallWithContext(ctx, serviceIface+".OpenSession", 0, algorithmDH, dbus.MakeVariant(keys.public.Bytes()))
	if call.Err != nil {
		var dbusErr dbus.Error
		if errors.As(call.Err, &dbusErr) && dbusErr.Name == errNotSupported {
			return nil, dbusErr
		}
		return nil, fmt.Errorf("opening a keyring session failed: %w", call.Err)
	}
	if err := call.Store(&output, &path); err != nil {
		return nil, fmt.Errorf("opening a keyring session failed: %w", err)
	}
	sess := &session{path: path}
	peer, ok := output.Value().([]byte)
	if !ok {
		c.closeSession(sess)
		return nil, errors.New("opening a keyring session failed: no public key in the reply")
	}
	shared, err := keys.sharedSecret(new(big.Int).SetBytes(peer))
	if err == nil {
		sess.key, err = deriveKey(shared)
	}
	if err != nil {
		c.closeSession(sess)
		return nil, err
	}
	return sess, nil
}

func (c *Client) closeSession(sess *session) {
	ctx, cancel := context.WithTimeout(context.Background(), dismissTimeout)
	defer cancel()
	c.conn.Object(serviceName, sess.path).CallWithContext(ctx, sessionIface+".Close", 0)
}
