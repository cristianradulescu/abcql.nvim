package keyring

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"math/big"

	"github.com/godbus/dbus/v5"
)

// Session algorithms of the Secret Service API.
const (
	algorithmDH    = "dh-ietf1024-sha256-aes128-cbc-pkcs7"
	algorithmPlain = "plain"
)

// ietf1024Prime is the 1024-bit MODP group of RFC 2409 (the "Second Oakley
// Group"), generator 2: the group dh-ietf1024-sha256-aes128-cbc-pkcs7 uses.
var ietf1024Prime, _ = new(big.Int).SetString(
	"FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1"+
		"29024E088A67CC74020BBEA63B139B22514A08798E3404DD"+
		"EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245"+
		"E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"+
		"EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381"+
		"FFFFFFFFFFFFFFFF", 16)

var ietf1024Generator = big.NewInt(2)

// primeBytes is the size of the prime: the shared secret is padded to it.
const primeBytes = 128

// dhKeypair is the client's half of the DH exchange.
type dhKeypair struct {
	private *big.Int
	public  *big.Int
}

// newDHKeypair picks a private exponent in [2, p-2] and its public value.
func newDHKeypair() (*dhKeypair, error) {
	limit := new(big.Int).Sub(ietf1024Prime, big.NewInt(3))
	x, err := rand.Int(rand.Reader, limit)
	if err != nil {
		return nil, err
	}
	x.Add(x, big.NewInt(2))
	return &dhKeypair{private: x, public: new(big.Int).Exp(ietf1024Generator, x, ietf1024Prime)}, nil
}

// sharedSecret is peer^private mod p, big-endian and left-padded with zero
// bytes to the size of the prime, as libsecret and gnome-keyring compute it.
func (k *dhKeypair) sharedSecret(peer *big.Int) ([]byte, error) {
	one := big.NewInt(1)
	if peer.Cmp(one) <= 0 || peer.Cmp(new(big.Int).Sub(ietf1024Prime, one)) >= 0 {
		return nil, errors.New("invalid public key from the Secret Service")
	}
	return new(big.Int).Exp(peer, k.private, ietf1024Prime).FillBytes(make([]byte, primeBytes)), nil
}

// deriveKey turns the shared secret into the AES-128 key: HKDF-SHA256 with no
// salt and no info.
func deriveKey(shared []byte) ([]byte, error) {
	return hkdf.Key(sha256.New, shared, nil, "", aes.BlockSize)
}

// encrypt AES-128-CBC encrypts plaintext with PKCS#7 padding under a random
// IV, returning (iv, ciphertext): a Secret's parameters and value.
func encrypt(key, plaintext []byte) ([]byte, []byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, nil, err
	}
	pad := aes.BlockSize - len(plaintext)%aes.BlockSize
	padded := append(append([]byte{}, plaintext...), bytes.Repeat([]byte{byte(pad)}, pad)...)
	iv := make([]byte, aes.BlockSize)
	if _, err := rand.Read(iv); err != nil {
		return nil, nil, err
	}
	out := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(out, padded)
	return iv, out, nil
}

// decrypt reverses encrypt.
func decrypt(key, iv, ciphertext []byte) ([]byte, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	if len(iv) != aes.BlockSize || len(ciphertext) == 0 || len(ciphertext)%aes.BlockSize != 0 {
		return nil, errors.New("malformed encrypted secret from the Secret Service")
	}
	out := make([]byte, len(ciphertext))
	cipher.NewCBCDecrypter(block, iv).CryptBlocks(out, ciphertext)
	pad := int(out[len(out)-1])
	if pad == 0 || pad > aes.BlockSize || !bytes.Equal(out[len(out)-pad:], bytes.Repeat([]byte{byte(pad)}, pad)) {
		return nil, errors.New("could not decrypt the secret from the Secret Service (bad padding)")
	}
	return out[:len(out)-pad], nil
}

// session is an open Secret Service session: its object path, and the AES key
// for a DH session (nil for plain).
type session struct {
	path dbus.ObjectPath
	key  []byte
}

// wrap turns a plaintext value into a Secret for this session.
func (s *session) wrap(value []byte) (secretValue, error) {
	if s.key == nil {
		return secretValue{Session: s.path, Parameters: []byte{}, Value: value, ContentType: "text/plain"}, nil
	}
	iv, ct, err := encrypt(s.key, value)
	if err != nil {
		return secretValue{}, fmt.Errorf("failed to encrypt the secret: %w", err)
	}
	return secretValue{Session: s.path, Parameters: iv, Value: ct, ContentType: "text/plain"}, nil
}

// unwrap returns the plaintext of a Secret received in this session.
func (s *session) unwrap(v secretValue) ([]byte, error) {
	if s.key == nil {
		return v.Value, nil
	}
	return decrypt(s.key, v.Parameters, v.Value)
}
