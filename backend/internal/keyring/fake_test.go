package keyring

import (
	"bufio"
	"context"
	"fmt"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

// startBus runs a private dbus-daemon for one test and returns its address.
// The test is skipped when dbus-daemon isn't installed.
func startBus(t *testing.T) string {
	t.Helper()
	daemon, err := exec.LookPath("dbus-daemon")
	if err != nil {
		t.Skip("dbus-daemon not installed")
	}
	dir := t.TempDir()
	config := filepath.Join(dir, "bus.conf")
	err = os.WriteFile(config, []byte(`<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>session</type>
  <listen>unix:path=`+filepath.Join(dir, "bus")+`</listen>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow eavesdrop="true"/>
    <allow own="*"/>
  </policy>
</busconfig>
`), 0o600)
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(daemon, "--config-file="+config, "--nofork", "--print-address=1")
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cmd.Process.Kill()
		cmd.Wait()
	})
	line, err := bufio.NewReader(stdout).ReadString('\n')
	if err != nil {
		t.Fatalf("dbus-daemon gave no address: %v", err)
	}
	return strings.TrimSpace(line)
}

// connectBus opens an authenticated connection to a private bus.
func connectBus(t *testing.T, address string) *dbus.Conn {
	t.Helper()
	conn, err := dbus.Connect(address)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	return conn
}

const collPath = dbus.ObjectPath("/org/freedesktop/secrets/collection/login")

type fakeItem struct {
	path  dbus.ObjectPath
	attrs map[string]string
	label string
	value []byte
}

// fakeService is an in-memory Secret Service with one collection.
type fakeService struct {
	t    *testing.T
	conn *dbus.Conn

	mu sync.Mutex
	// rejectDH answers OpenSession with NotSupported for the DH algorithm.
	rejectDH bool
	// noDefault: no collection has the "default" alias until CreateCollection.
	noDefault bool
	locked    bool
	// promptAction is what a prompt does when shown: "complete" (default),
	// "dismiss" or "hang".
	promptAction string
	items        []*fakeItem
	sessions     map[dbus.ObjectPath][]byte
	algorithms   []string
	promptsShown int
	dismissed    []dbus.ObjectPath
	closed       []dbus.ObjectPath
	nextID       int
}

func newFakeService(t *testing.T, address string) *fakeService {
	t.Helper()
	f := &fakeService{t: t, conn: connectBus(t, address), sessions: map[dbus.ObjectPath][]byte{}}
	must(t, f.conn.Export(fakeServiceObj{f}, servicePath, serviceIface))
	f.exportCollection()
	reply, err := f.conn.RequestName(serviceName, dbus.NameFlagDoNotQueue)
	if err != nil || reply != dbus.RequestNameReplyPrimaryOwner {
		t.Fatalf("RequestName: %v %v", reply, err)
	}
	return f
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func (f *fakeService) exportCollection() {
	must(f.t, f.conn.Export(fakeCollectionObj{f}, collPath, collectionIface))
	must(f.t, f.conn.Export(fakeProps{f: f, path: collPath}, collPath, "org.freedesktop.DBus.Properties"))
}

func (f *fakeService) id(kind string) dbus.ObjectPath {
	f.nextID++
	return dbus.ObjectPath(fmt.Sprintf("/org/freedesktop/secrets/%s/%d", kind, f.nextID))
}

// newPrompt exports a prompt whose completion runs done (under f.mu) and
// sends its result.
func (f *fakeService) newPrompt(done func() dbus.Variant) dbus.ObjectPath {
	path := f.id("prompt")
	must(f.t, f.conn.Export(&fakePromptObj{f: f, path: path, done: done}, path, promptIface))
	return path
}

func (f *fakeService) lockedErr() *dbus.Error {
	return dbus.NewError("org.freedesktop.Secret.Error.IsLocked", []any{"locked"})
}

type fakeServiceObj struct{ f *fakeService }

func (s fakeServiceObj) OpenSession(algorithm string, input dbus.Variant) (dbus.Variant, dbus.ObjectPath, *dbus.Error) {
	f := s.f
	f.mu.Lock()
	defer f.mu.Unlock()
	f.algorithms = append(f.algorithms, algorithm)
	switch algorithm {
	case algorithmPlain:
		path := f.id("session")
		f.sessions[path] = nil
		must(f.t, f.conn.Export(fakeSessionObj{f, path}, path, sessionIface))
		return dbus.MakeVariant(""), path, nil
	case algorithmDH:
		if f.rejectDH {
			return dbus.Variant{}, "", dbus.NewError(errNotSupported, []any{"no DH"})
		}
		peer, _ := input.Value().([]byte)
		keys, err := newDHKeypair()
		if err != nil {
			return dbus.Variant{}, "", dbus.MakeFailedError(err)
		}
		shared, err := keys.sharedSecret(new(big.Int).SetBytes(peer))
		if err != nil {
			return dbus.Variant{}, "", dbus.MakeFailedError(err)
		}
		key, _ := deriveKey(shared)
		path := f.id("session")
		f.sessions[path] = key
		must(f.t, f.conn.Export(fakeSessionObj{f, path}, path, sessionIface))
		return dbus.MakeVariant(keys.public.Bytes()), path, nil
	}
	return dbus.Variant{}, "", dbus.NewError(errNotSupported, []any{"unknown algorithm"})
}

func matches(item *fakeItem, attrs map[string]string) bool {
	for k, v := range attrs {
		if item.attrs[k] != v {
			return false
		}
	}
	return true
}

func (s fakeServiceObj) SearchItems(attrs map[string]string) ([]dbus.ObjectPath, []dbus.ObjectPath, *dbus.Error) {
	f := s.f
	f.mu.Lock()
	defer f.mu.Unlock()
	found := []dbus.ObjectPath{}
	for _, item := range f.items {
		if matches(item, attrs) {
			found = append(found, item.path)
		}
	}
	if f.locked {
		return []dbus.ObjectPath{}, found, nil
	}
	return found, []dbus.ObjectPath{}, nil
}

func (s fakeServiceObj) Unlock(objects []dbus.ObjectPath) ([]dbus.ObjectPath, dbus.ObjectPath, *dbus.Error) {
	f := s.f
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.locked {
		return objects, noPrompt, nil
	}
	return []dbus.ObjectPath{}, f.newPrompt(func() dbus.Variant {
		f.locked = false
		return dbus.MakeVariant(objects)
	}), nil
}

func (s fakeServiceObj) ReadAlias(name string) (dbus.ObjectPath, *dbus.Error) {
	f := s.f
	f.mu.Lock()
	defer f.mu.Unlock()
	if name != defaultAlias || f.noDefault {
		return noPrompt, nil
	}
	return collPath, nil
}

func (s fakeServiceObj) CreateCollection(props map[string]dbus.Variant, alias string) (dbus.ObjectPath, dbus.ObjectPath, *dbus.Error) {
	f := s.f
	f.mu.Lock()
	defer f.mu.Unlock()
	if label, _ := props[collectionIface+".Label"].Value().(string); label != defaultCollLabel || alias != defaultAlias {
		return "", "", dbus.MakeFailedError(fmt.Errorf("unexpected collection %q alias %q", label, alias))
	}
	return noPrompt, f.newPrompt(func() dbus.Variant {
		f.noDefault = false
		return dbus.MakeVariant(collPath)
	}), nil
}

type fakeCollectionObj struct{ f *fakeService }

func (c fakeCollectionObj) CreateItem(props map[string]dbus.Variant, secret secretValue, replace bool) (dbus.ObjectPath, dbus.ObjectPath, *dbus.Error) {
	f := c.f
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.locked {
		return "", "", f.lockedErr()
	}
	key, ok := f.sessions[secret.Session]
	if !ok {
		return "", "", dbus.MakeFailedError(fmt.Errorf("no session %s", secret.Session))
	}
	value := secret.Value
	if key != nil {
		var err error
		if value, err = decrypt(key, secret.Parameters, secret.Value); err != nil {
			return "", "", dbus.MakeFailedError(err)
		}
	}
	label, _ := props[itemIface+".Label"].Value().(string)
	attrs, _ := props[itemIface+".Attributes"].Value().(map[string]string)
	if replace {
		for _, item := range f.items {
			if len(item.attrs) == len(attrs) && matches(item, attrs) {
				item.label, item.value = label, value
				return item.path, noPrompt, nil
			}
		}
	}
	item := &fakeItem{path: f.id("item"), attrs: attrs, label: label, value: value}
	f.items = append(f.items, item)
	must(f.t, f.conn.Export(fakeItemObj{f, item}, item.path, itemIface))
	return item.path, noPrompt, nil
}

type fakeProps struct {
	f    *fakeService
	path dbus.ObjectPath
}

func (p fakeProps) Get(iface, name string) (dbus.Variant, *dbus.Error) {
	p.f.mu.Lock()
	defer p.f.mu.Unlock()
	if name == "Locked" {
		return dbus.MakeVariant(p.f.locked), nil
	}
	return dbus.Variant{}, dbus.MakeFailedError(fmt.Errorf("no property %s.%s", iface, name))
}

type fakeItemObj struct {
	f    *fakeService
	item *fakeItem
}

func (i fakeItemObj) GetSecret(sessionPath dbus.ObjectPath) (secretValue, *dbus.Error) {
	f := i.f
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.locked {
		return secretValue{}, f.lockedErr()
	}
	key, ok := f.sessions[sessionPath]
	if !ok {
		return secretValue{}, dbus.MakeFailedError(fmt.Errorf("no session %s", sessionPath))
	}
	sess := &session{path: sessionPath, key: key}
	v, err := sess.wrap(i.item.value)
	if err != nil {
		return secretValue{}, dbus.MakeFailedError(err)
	}
	return v, nil
}

type fakeSessionObj struct {
	f    *fakeService
	path dbus.ObjectPath
}

func (s fakeSessionObj) Close() *dbus.Error {
	s.f.mu.Lock()
	defer s.f.mu.Unlock()
	delete(s.f.sessions, s.path)
	s.f.closed = append(s.f.closed, s.path)
	return nil
}

type fakePromptObj struct {
	f    *fakeService
	path dbus.ObjectPath
	done func() dbus.Variant
}

func (p *fakePromptObj) Prompt(windowID string) *dbus.Error {
	f := p.f
	f.mu.Lock()
	f.promptsShown++
	action := f.promptAction
	f.mu.Unlock()
	switch action {
	case "hang":
	case "dismiss":
		go f.conn.Emit(p.path, promptIface+".Completed", true, dbus.MakeVariant(""))
	default:
		go func() {
			// after the reply, as a real prompt completes later
			time.Sleep(10 * time.Millisecond)
			f.mu.Lock()
			result := p.done()
			f.mu.Unlock()
			f.conn.Emit(p.path, promptIface+".Completed", false, result)
		}()
	}
	return nil
}

func (p *fakePromptObj) Dismiss() *dbus.Error {
	p.f.mu.Lock()
	defer p.f.mu.Unlock()
	p.f.dismissed = append(p.f.dismissed, p.path)
	return nil
}

// newTestClient starts a bus with a fake Secret Service and a client on it.
func newTestClient(t *testing.T) (*Client, *fakeService) {
	t.Helper()
	address := startBus(t)
	f := newFakeService(t, address)
	return NewClient(connectBus(t, address)), f
}

func testContext(t *testing.T) context.Context {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	t.Cleanup(cancel)
	return ctx
}

// set changes the fake's state under its lock.
func (f *fakeService) set(change func()) {
	f.mu.Lock()
	defer f.mu.Unlock()
	change()
}

func (f *fakeService) snapshot() (items []fakeItem, algorithms []string, shown int, dismissed, closed []dbus.ObjectPath, sessions int) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, item := range f.items {
		items = append(items, *item)
	}
	return items, slices.Clone(f.algorithms), f.promptsShown, slices.Clone(f.dismissed), slices.Clone(f.closed), len(f.sessions)
}
