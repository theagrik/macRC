package auth

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCredentialsPersistHashedAndRevoke(t *testing.T) {
	dir := t.TempDir()
	s, e := Open(dir)
	if e != nil {
		t.Fatal(e)
	}
	d, token, e := s.Issue("Phone", "device")
	if e != nil {
		t.Fatal(e)
	}
	if len(token) != 64 || !s.Valid(token) || s.Valid("invalid") {
		t.Fatal("bad token validation")
	}
	b, _ := os.ReadFile(filepath.Join(dir, "authorized_devices.json"))
	if strings.Contains(string(b), token) {
		t.Fatal("plaintext token persisted")
	}
	s, e = Open(dir)
	if e != nil || !s.Valid(token) {
		t.Fatal("token lost on restart")
	}
	if s.List()[0].Hash != "" {
		t.Fatal("hash leaked to list")
	}
	if e = s.Revoke(d.ID); e != nil || s.Valid(token) {
		t.Fatal("revocation failed")
	}
	s, _ = Open(dir)
	if s.Valid(token) {
		t.Fatal("revocation not persisted")
	}
	st, _ := os.Stat(filepath.Join(dir, "authorized_devices.json"))
	if st.Mode().Perm() != 0600 {
		t.Fatal("credential permissions")
	}
}
func TestCertificateStableAndPrivate(t *testing.T) {
	dir := t.TempDir()
	cert, pin, e := Certificate(dir)
	if e != nil {
		t.Fatal(e)
	}
	h := sha256.Sum256(cert.Certificate[0])
	if pin != hex.EncodeToString(h[:]) {
		t.Fatal("incorrect fingerprint")
	}
	_, again, e := Certificate(dir)
	if e != nil || again != pin {
		t.Fatal("identity changed on restart")
	}
	st, _ := os.Stat(filepath.Join(dir, "tls.key"))
	if st.Mode().Perm() != 0600 {
		t.Fatal("key not private")
	}
}
