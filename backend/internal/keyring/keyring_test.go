package keyring

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"math/big"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestSharedSecretIsPaddedToThePrime(t *testing.T) {
	// 2^1 mod p = 2: one significant byte, padded with 127 zero bytes
	keys := &dhKeypair{private: big.NewInt(1)}
	shared, err := keys.sharedSecret(big.NewInt(2))
	if err != nil {
		t.Fatal(err)
	}
	if len(shared) != primeBytes || shared[primeBytes-1] != 2 || !bytes.Equal(shared[:primeBytes-1], make([]byte, primeBytes-1)) {
		t.Errorf("shared = %x", shared)
	}
}

func TestSharedSecretRejectsDegeneratePeers(t *testing.T) {
	keys, err := newDHKeypair()
	if err != nil {
		t.Fatal(err)
	}
	pMinus1 := new(big.Int).Sub(ietf1024Prime, big.NewInt(1))
	for _, peer := range []*big.Int{big.NewInt(0), big.NewInt(1), pMinus1, ietf1024Prime} {
		if _, err := keys.sharedSecret(peer); err == nil {
			t.Errorf("peer %v accepted", peer)
		}
	}
}

func TestDHBothSidesAgree(t *testing.T) {
	a, _ := newDHKeypair()
	b, _ := newDHKeypair()
	sa, err1 := a.sharedSecret(b.public)
	sb, err2 := b.sharedSecret(a.public)
	if err1 != nil || err2 != nil || !bytes.Equal(sa, sb) {
		t.Fatalf("%v %v", err1, err2)
	}
}

func TestDeriveKeyIsHKDFSHA256(t *testing.T) {
	// RFC 5869 test case 3 (no salt, no info), first 16 bytes of the OKM
	ikm := bytes.Repeat([]byte{0x0b}, 22)
	key, err := deriveKey(ikm)
	if err != nil {
		t.Fatal(err)
	}
	if got := hex.EncodeToString(key); got != "8da4e775a563c18f715f802a063c5a31" {
		t.Errorf("key = %s", got)
	}
}

func TestEncryptDecrypt(t *testing.T) {
	key := make([]byte, 16)
	rand.Read(key)
	for _, plain := range []string{"", "x", "exactly16bytes!!", " spaced pw \n", "ünïcode"} {
		iv, ct, err := encrypt(key, []byte(plain))
		if err != nil {
			t.Fatal(err)
		}
		if len(ct)%16 != 0 || len(ct) <= len(plain) {
			t.Errorf("%q: ciphertext of %d bytes", plain, len(ct))
		}
		got, err := decrypt(key, iv, ct)
		if err != nil || string(got) != plain {
			t.Errorf("%q: got %q, %v", plain, got, err)
		}
	}
	iv, ct, _ := encrypt(key, []byte("pw"))
	other := make([]byte, 16)
	rand.Read(other)
	if got, err := decrypt(other, iv, ct); err == nil && string(got) == "pw" {
		t.Error("decrypted with the wrong key")
	}
	if _, err := decrypt(key, iv[:8], ct); err == nil {
		t.Error("short IV accepted")
	}
}

func TestStoreAndLookupOverAnEncryptedSession(t *testing.T) {
	c, f := newTestClient(t)
	ctx := testContext(t)
	value := []byte(" pw with spaces\n")
	if err := c.Store(ctx, "abcql", "prod", "abcql prod", value); err != nil {
		t.Fatal(err)
	}
	got, err := c.Lookup(ctx, "abcql", "prod")
	if err != nil || !bytes.Equal(got, value) {
		t.Fatalf("got %q, %v", got, err)
	}
	items, algorithms, shown, _, closed, open := f.snapshot()
	if len(items) != 1 || items[0].label != "abcql prod" || len(items[0].attrs) != 2 ||
		items[0].attrs["service"] != "abcql" || items[0].attrs["account"] != "prod" {
		t.Errorf("items = %+v", items)
	}
	if !slices.Equal(algorithms, []string{algorithmDH, algorithmDH}) {
		t.Errorf("algorithms = %v", algorithms)
	}
	if shown != 0 || len(closed) != 2 || open != 0 {
		t.Errorf("prompts %d, closed %v, open %d", shown, closed, open)
	}
}

func TestLookupMatchesServiceAndAccount(t *testing.T) {
	c, f := newTestClient(t)
	ctx := testContext(t)
	// an item made by secret-tool on GNOME Keyring also carries xdg:schema
	f.mu.Lock()
	f.items = append(f.items,
		&fakeItem{path: "/org/freedesktop/secrets/collection/login/1", value: []byte("one"),
			attrs: map[string]string{"service": "abcql", "account": "one", "xdg:schema": "org.freedesktop.Secret.Generic"}},
		&fakeItem{path: "/org/freedesktop/secrets/collection/login/2", value: []byte("two"),
			attrs: map[string]string{"service": "abcql", "account": "two"}},
	)
	for _, item := range f.items {
		must(t, f.conn.Export(fakeItemObj{f, item}, item.path, itemIface))
	}
	f.mu.Unlock()
	for account, want := range map[string]string{"one": "one", "two": "two"} {
		got, err := c.Lookup(ctx, "abcql", account)
		if err != nil || string(got) != want {
			t.Errorf("%s: got %q, %v", account, got, err)
		}
	}
	if _, err := c.Lookup(ctx, "abcql", "three"); !errors.Is(err, ErrNotFound) {
		t.Errorf("missing account: %v", err)
	}
	if _, err := c.Lookup(ctx, "other", "one"); !errors.Is(err, ErrNotFound) {
		t.Errorf("other service: %v", err)
	}
}

func TestStoreReplacesTheItem(t *testing.T) {
	c, f := newTestClient(t)
	ctx := testContext(t)
	must(t, c.Store(ctx, "abcql", "prod", "abcql prod", []byte("old")))
	must(t, c.Store(ctx, "abcql", "prod", "abcql prod", []byte("new")))
	items, _, _, _, _, _ := f.snapshot()
	if len(items) != 1 || string(items[0].value) != "new" {
		t.Errorf("items = %+v", items)
	}
}

func TestLockedKeyringPromptsOnce(t *testing.T) {
	c, f := newTestClient(t)
	ctx := testContext(t)
	must(t, c.Store(ctx, "abcql", "prod", "abcql prod", []byte("pw")))
	f.set(func() { f.locked = true })

	got, err := c.Lookup(ctx, "abcql", "prod")
	if err != nil || string(got) != "pw" {
		t.Fatalf("got %q, %v", got, err)
	}
	if _, _, shown, _, _, _ := f.snapshot(); shown != 1 {
		t.Errorf("prompts shown: %d", shown)
	}
}

func TestStoreUnlocksALockedCollection(t *testing.T) {
	c, f := newTestClient(t)
	f.set(func() { f.locked = true })
	must(t, c.Store(testContext(t), "abcql", "prod", "abcql prod", []byte("pw")))
	if items, _, shown, _, _, _ := f.snapshot(); len(items) != 1 || shown != 1 {
		t.Errorf("items %+v, prompts shown %d", items, shown)
	}
}

func TestDismissedPrompt(t *testing.T) {
	c, f := newTestClient(t)
	ctx := testContext(t)
	must(t, c.Store(ctx, "abcql", "prod", "abcql prod", []byte("pw")))
	f.set(func() { f.locked, f.promptAction = true, "dismiss" })
	if _, err := c.Lookup(ctx, "abcql", "prod"); !errors.Is(err, ErrDismissed) {
		t.Errorf("lookup: %v", err)
	}
	if err := c.Store(ctx, "abcql", "prod", "abcql prod", []byte("x")); !errors.Is(err, ErrDismissed) {
		t.Errorf("store: %v", err)
	}
}

func TestUnansweredPromptTimesOutAndIsDismissed(t *testing.T) {
	c, f := newTestClient(t)
	must(t, c.Store(testContext(t), "abcql", "prod", "abcql prod", []byte("pw")))
	f.set(func() { f.locked, f.promptAction = true, "hang" })

	ctx, cancel := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancel()
	started := time.Now()
	_, err := c.Lookup(ctx, "abcql", "prod")
	if !errors.Is(err, context.DeadlineExceeded) || time.Since(started) > 2*time.Second {
		t.Fatalf("err %v after %v", err, time.Since(started))
	}
	if _, _, shown, dismissed, _, _ := f.snapshot(); shown != 1 || len(dismissed) != 1 {
		t.Errorf("shown %d, dismissed %v", shown, dismissed)
	}
}

func TestPlainSessionWhenDHIsNotSupported(t *testing.T) {
	c, f := newTestClient(t)
	f.set(func() { f.rejectDH = true })
	ctx := testContext(t)
	must(t, c.Store(ctx, "abcql", "prod", "abcql prod", []byte("pw")))
	got, err := c.Lookup(ctx, "abcql", "prod")
	if err != nil || string(got) != "pw" {
		t.Fatalf("got %q, %v", got, err)
	}
	if _, algorithms, _, _, _, _ := f.snapshot(); !slices.Equal(algorithms, []string{algorithmDH, algorithmPlain, algorithmDH, algorithmPlain}) {
		t.Errorf("algorithms = %v", algorithms)
	}
}

func TestStoreCreatesTheDefaultCollection(t *testing.T) {
	c, f := newTestClient(t)
	f.set(func() { f.noDefault = true })
	must(t, c.Store(testContext(t), "abcql", "prod", "abcql prod", []byte("pw")))
	f.mu.Lock()
	created := !f.noDefault
	f.mu.Unlock()
	if items, _, shown, _, _, _ := f.snapshot(); len(items) != 1 || shown != 1 || !created {
		t.Errorf("items %+v, prompts shown %d", items, shown)
	}
}

func TestAvailable(t *testing.T) {
	c, _ := newTestClient(t)
	ok, reason, err := c.Available(testContext(t))
	if err != nil || !ok || reason != "" {
		t.Errorf("with a service: %v %q %v", ok, reason, err)
	}

	empty := NewClient(connectBus(t, startBus(t)))
	ok, reason, err = empty.Available(testContext(t))
	if err != nil || ok || reason != "no Secret Service on the session bus" {
		t.Errorf("without one: %v %q %v", ok, reason, err)
	}
}

// TestLiveKeyring talks to the session's real Secret Service (GNOME Keyring,
// KeePassXC, ...). It stores, reads, replaces and deletes an item under the
// service "abcql-test", and checks the encrypted session when the shared
// secret has a leading zero byte (padding). Run it with ABCQL_TEST_KEYRING=1.
func TestLiveKeyring(t *testing.T) {
	if os.Getenv("ABCQL_TEST_KEYRING") != "1" {
		t.Skip("set ABCQL_TEST_KEYRING=1 to use the session keyring")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	c, err := Connect(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	account := "live-" + time.Now().Format("150405.000000")
	defer deleteItems(t, c, "abcql-test", account)
	must(t, c.Store(ctx, "abcql-test", account, "abcql "+account, []byte("first")))
	must(t, c.Store(ctx, "abcql-test", account, "abcql "+account, []byte(" second\n")))
	got, err := c.Lookup(ctx, "abcql-test", account)
	if err != nil || string(got) != " second\n" {
		t.Fatalf("got %q, %v", got, err)
	}
	var unlocked, locked []dbus.ObjectPath
	must(t, c.service().CallWithContext(ctx, serviceIface+".SearchItems", 0, attributes("abcql-test", account)).Store(&unlocked, &locked))
	if len(unlocked)+len(locked) != 1 {
		t.Errorf("store did not replace: %v %v", unlocked, locked)
	}

	// Open sessions until one has a short shared secret, then read through it.
	for i := 0; i < 4000; i++ {
		keys, err := newDHKeypair()
		must(t, err)
		var output dbus.Variant
		var path dbus.ObjectPath
		must(t, c.service().CallWithContext(ctx, serviceIface+".OpenSession", 0, algorithmDH, dbus.MakeVariant(keys.public.Bytes())).Store(&output, &path))
		sess := &session{path: path}
		peer := new(big.Int).SetBytes(output.Value().([]byte))
		if len(new(big.Int).Exp(peer, keys.private, ietf1024Prime).Bytes()) == primeBytes {
			c.closeSession(sess)
			continue
		}
		shared, err := keys.sharedSecret(peer)
		must(t, err)
		sess.key, err = deriveKey(shared)
		must(t, err)
		var secret secretValue
		must(t, c.conn.Object(serviceName, unlocked[0]).CallWithContext(ctx, itemIface+".GetSecret", 0, path).Store(&secret))
		c.closeSession(sess)
		got, err := sess.unwrap(secret)
		if err != nil || string(got) != " second\n" {
			t.Fatalf("short shared secret (session %d): got %q, %v", i, got, err)
		}
		return
	}
	t.Error("no session with a short shared secret in 4000 tries")
}

func deleteItems(t *testing.T, c *Client, service, account string) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	var unlocked, locked []dbus.ObjectPath
	if err := c.service().CallWithContext(ctx, serviceIface+".SearchItems", 0, attributes(service, account)).Store(&unlocked, &locked); err != nil {
		t.Errorf("cleanup: %v", err)
		return
	}
	for _, item := range append(unlocked, locked...) {
		var prompt dbus.ObjectPath
		if err := c.conn.Object(serviceName, item).CallWithContext(ctx, itemIface+".Delete", 0).Store(&prompt); err != nil {
			t.Errorf("cleanup %s: %v", item, err)
		}
	}
}
