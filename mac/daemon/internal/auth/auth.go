package auth

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"math/big"
	"os"
	"path/filepath"
	"sync"
	"time"
)

type Device struct {
	ID        string    `json:"id"`
	Label     string    `json:"label"`
	Kind      string    `json:"kind"`
	Hash      string    `json:"hash,omitempty"`
	CreatedAt time.Time `json:"created_at"`
}
type Store struct {
	mu      sync.RWMutex
	path    string
	devices []Device
}

func Secret() string {
	b := make([]byte, 32)
	if _, e := rand.Read(b); e != nil {
		panic(e)
	}
	return hex.EncodeToString(b)
}
func digest(s string) string { h := sha256.Sum256([]byte(s)); return hex.EncodeToString(h[:]) }
func Open(dir string) (*Store, error) {
	if e := os.MkdirAll(dir, 0700); e != nil {
		return nil, e
	}
	if e := os.Chmod(dir, 0700); e != nil {
		return nil, e
	}
	s := &Store{path: filepath.Join(dir, "authorized_devices.json"), devices: []Device{}}
	b, e := os.ReadFile(s.path)
	if os.IsNotExist(e) {
		return s, nil
	}
	if e != nil {
		return nil, e
	}
	e = json.Unmarshal(b, &s.devices)
	return s, e
}
func (s *Store) save() error {
	b, e := json.MarshalIndent(s.devices, "", "  ")
	if e != nil {
		return e
	}
	tmp := s.path + ".tmp"
	if e = os.WriteFile(tmp, b, 0600); e != nil {
		return e
	}
	return os.Rename(tmp, s.path)
}
func (s *Store) Issue(label, kind string) (Device, string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	token := Secret()
	d := Device{ID: Secret()[:16], Label: label, Kind: kind, Hash: digest(token), CreatedAt: time.Now().UTC()}
	s.devices = append(s.devices, d)
	if e := s.save(); e != nil {
		s.devices = s.devices[:len(s.devices)-1]
		return Device{}, "", e
	}
	d.Hash = ""
	return d, token, nil
}
func (s *Store) Valid(token string) bool {
	if len(token) != 64 {
		return false
	}
	h := digest(token)
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, d := range s.devices {
		if subtle.ConstantTimeCompare([]byte(h), []byte(d.Hash)) == 1 {
			return true
		}
	}
	return false
}
func (s *Store) List() []Device {
	s.mu.RLock()
	defer s.mu.RUnlock()
	r := append([]Device{}, s.devices...)
	for i := range r {
		r[i].Hash = ""
	}
	return r
}
func (s *Store) Revoke(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	old := append([]Device{}, s.devices...)
	for i, d := range s.devices {
		if d.ID == id {
			s.devices = append(s.devices[:i], s.devices[i+1:]...)
			if e := s.save(); e != nil {
				s.devices = old
				return e
			}
			return nil
		}
	}
	return errors.New("credential not found")
}
func Certificate(dir string) (tls.Certificate, string, error) {
	cp, kp := filepath.Join(dir, "tls.crt"), filepath.Join(dir, "tls.key")
	if _, e := os.Stat(cp); os.IsNotExist(e) {
		if _, e = os.Stat(kp); e == nil {
			return tls.Certificate{}, "", errors.New("certificate missing with existing key; restore both files")
		}
		key, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if e != nil {
			return tls.Certificate{}, "", e
		}
		serial, _ := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
		host, _ := os.Hostname()
		template := &x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: host + " macRC"}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().AddDate(10, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, DNSNames: []string{host, "localhost"}}
		der, e := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
		if e != nil {
			return tls.Certificate{}, "", e
		}
		kb, e := x509.MarshalECPrivateKey(key)
		if e != nil {
			return tls.Certificate{}, "", e
		}
		if e = os.WriteFile(kp, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: kb}), 0600); e != nil {
			return tls.Certificate{}, "", e
		}
		if e = os.WriteFile(cp, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0600); e != nil {
			return tls.Certificate{}, "", e
		}
	}
	cert, e := tls.LoadX509KeyPair(cp, kp)
	if e != nil {
		return cert, "", e
	}
	h := sha256.Sum256(cert.Certificate[0])
	return cert, hex.EncodeToString(h[:]), nil
}
