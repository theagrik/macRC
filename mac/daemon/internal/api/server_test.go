package api

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"github.com/gorilla/websocket"
	"macrc/internal/auth"
	"macrc/internal/quotas"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeBridge struct {
	mu      sync.Mutex
	calls   []map[string]any
	approve bool
}

func (f *fakeBridge) Call(ctx context.Context, c map[string]any) (map[string]any, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, c)
	if c["type"] == "pair" {
		return map[string]any{"approved": f.approve}, nil
	}
	return map[string]any{"text": "fixture"}, nil
}
func setup(t *testing.T, approved bool) (*Server, *fakeBridge, string, string) {
	t.Helper()
	dir := t.TempDir()
	store, e := auth.Open(dir)
	if e != nil {
		t.Fatal(e)
	}
	d, token, e := store.Issue("test", "api_key")
	if e != nil {
		t.Fatal(e)
	}
	f := &fakeBridge{approve: approved}
	return New(context.Background(), store, f, quotas.New(dir, t.TempDir())), f, token, d.ID
}
func request(s *Server, method, path, token, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.RemoteAddr = "192.0.2.1:1234"
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	return w
}
func TestAuthenticationAndCommandBoundary(t *testing.T) {
	s, f, key, _ := setup(t, true)
	if r := request(s, "POST", "/api/v1/command", "", `{"type":"power","action":"shutdown"}`); r.Code != 401 {
		t.Fatal(r.Code)
	}
	bad := []string{`{"type":"exec","command":"anything"}`, `{"type":"volume","value":2}`, `{"type":"media","action":"play_pause|next"}`, `{"type":"move","dx":2001,"dy":0}`, `{"type":"key","key":"c","modifiers":["shell"]}`, `{"type":"power","action":"shutdown;anything"}`}
	for _, b := range bad {
		r := request(s, "POST", "/api/v1/command", key, b)
		if r.Code != 422 {
			t.Fatalf("accepted %s: %d", b, r.Code)
		}
	}
	if len(f.calls) != 0 {
		t.Fatal("invalid or unauthorized command reached bridge")
	}
	r := request(s, "POST", "/api/v1/command", key, `{"type":"move","dx":2,"dy":3}`)
	if r.Code != 200 || len(f.calls) != 1 {
		t.Fatal("valid command not dispatched")
	}
	r = request(s, "POST", "/api/v1/command", key, `{"type":"click","button":"left"} {}`)
	if r.Code != 400 {
		t.Fatal("trailing JSON accepted")
	}
	r = request(s, "POST", "/api/v1/clipboard", key, `{"text":"`+strings.Repeat("x", 32769)+`"}`)
	if r.Code != 400 {
		t.Fatal("clipboard size unchecked")
	}
}
func TestPairingApprovalSingleUseAndDenial(t *testing.T) {
	for _, approve := range []bool{true, false} {
		s, _, _, _ := setup(t, approve)
		r := request(s, "POST", "/api/v1/pair", "", `{"name":"Fixture Phone","os":"ios","identifier":"fixture-device"}`)
		if r.Code != 202 {
			t.Fatal(r.Body.String())
		}
		var p map[string]string
		json.Unmarshal(r.Body.Bytes(), &p)
		if len(p["code"]) != 6 || len(p["id"]) != 64 {
			t.Fatal("weak pairing credentials")
		}
		var result *httptest.ResponseRecorder
		for i := 0; i < 100; i++ {
			result = request(s, "GET", "/api/v1/pair/"+p["id"], "", "")
			if result.Code != 202 {
				break
			}
			time.Sleep(time.Millisecond)
		}
		if approve {
			if result.Code != 200 {
				t.Fatal(result.Code)
			}
			var b map[string]any
			json.Unmarshal(result.Body.Bytes(), &b)
			if !s.Store.Valid(b["token"].(string)) {
				t.Fatal("issued token invalid")
			}
		} else if result.Code != 403 {
			t.Fatal("denied device authorized")
		}
		if request(s, "GET", "/api/v1/pair/"+p["id"], "", "").Code != 404 {
			t.Fatal("pairing poll credential reused")
		}
	}
}
func TestAutomaticPairingRequiresProofAndApproval(t *testing.T) {
	s, bridge, _, _ := setup(t, true)
	s.Fingerprint = strings.Repeat("a", 64)
	nonce := strings.Repeat("b", 64)
	commitment := sha256.Sum256([]byte(nonce))
	body := `{"name":"Test phone","os":"ios","identifier":"test-device","commitment":"` + hex.EncodeToString(commitment[:]) + `"}`
	start := request(s, "POST", "/api/v1/pair", "", body)
	var response map[string]string
	if start.Code != 202 || json.Unmarshal(start.Body.Bytes(), &response) != nil ||
		response["status"] != "committed" || response["code"] != "" {
		t.Fatal(start.Code, start.Body.String())
	}
	path := "/api/v1/pair/" + response["id"]
	if r := request(s, "POST", path+"/verify", "", `{"nonce":"`+strings.Repeat("c", 64)+`"}`); r.Code != 403 {
		t.Fatal(r.Code, r.Body.String())
	}
	if r := request(s, "GET", path, "", ""); r.Code != 202 || !strings.Contains(r.Body.String(), "committed") {
		t.Fatal(r.Code, r.Body.String())
	}
	if r := request(s, "POST", path+"/verify", "", `{"nonce":"`+nonce+`"}`); r.Code != 202 {
		t.Fatal(r.Code, r.Body.String())
	}
	deadline := time.Now().Add(time.Second)
	for {
		r := request(s, "GET", path, "", "")
		if r.Code == 200 {
			break
		}
		if r.Code != 202 || time.Now().After(deadline) {
			t.Fatal(r.Code, r.Body.String())
		}
		time.Sleep(time.Millisecond)
	}
	bridge.mu.Lock()
	defer bridge.mu.Unlock()
	if len(bridge.calls) != 1 || bridge.calls[0]["code"] != pairingCode(s.Fingerprint, response["id"], nonce) {
		t.Fatal("Mac did not receive the certificate-bound comparison code")
	}
	if r := request(s, "GET", path, "", ""); r.Code != 404 {
		t.Fatal("pairing token was not single-use", r.Code)
	}
}

func TestWebSocketDispatchAndRevocation(t *testing.T) {
	s, _, key, id := setup(t, true)
	server := httptest.NewServer(s.Handler())
	defer server.Close()
	h := http.Header{"Authorization": []string{"Bearer " + key}}
	c, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http")+"/api/v1/ws", h)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	var v map[string]any
	c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if e = c.ReadJSON(&v); e != nil || v["type"] != "state" {
		t.Fatal("missing initial state", e)
	}
	c.WriteJSON(map[string]any{"type": "click", "button": "left", "id": "fixture"})
	if e = c.ReadJSON(&v); e != nil || v["type"] != "ack" || v["id"] != "fixture" {
		t.Fatal("missing ack", e)
	}
	if e = s.Store.Revoke(id); e != nil {
		t.Fatal(e)
	}
	if request(s, "GET", "/api/v1/state", key, "").Code != 401 {
		t.Fatal("revoked token still works")
	}
	if e = c.ReadJSON(&v); e == nil {
		t.Fatal("revoked websocket still connected")
	}
}

func TestReserveRetryDoesNotRepeatAction(t *testing.T) {
	s, f, key, _ := setup(t, true)
	send := func(body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/api/v1/command", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+key)
		r.Header.Set("X-Request-ID", "fixture-request-123")
		w := httptest.NewRecorder()
		s.Handler().ServeHTTP(w, r)
		return w
	}
	body := `{"type":"power","action":"sleep"}`
	a, b := send(body), send(body)
	if a.Code != 200 || b.Code != 200 || a.Body.String() != b.Body.String() {
		t.Fatal("retry did not replay acknowledgement")
	}
	f.mu.Lock()
	n := len(f.calls)
	f.mu.Unlock()
	if n != 1 {
		t.Fatal("duplicate action reached fake bridge")
	}
	if send(`{"type":"power","action":"wake"}`).Code != 409 {
		t.Fatal("reused ID changed action")
	}
}

func TestPinnedHTTPSIdentity(t *testing.T) {
	s, _, key, _ := setup(t, true)
	cert, pin, e := auth.Certificate(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	server := httptest.NewUnstartedServer(s.Handler())
	server.TLS = &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12}
	server.StartTLS()
	defer server.Close()
	transport := &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true, VerifyConnection: func(state tls.ConnectionState) error {
		hash := sha256.Sum256(state.PeerCertificates[0].Raw)
		if hex.EncodeToString(hash[:]) != pin {
			return errors.New("pin mismatch")
		}
		return nil
	}}}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport}
	r, _ := http.NewRequest("GET", server.URL+"/api/v1/state", nil)
	r.Header.Set("Authorization", "Bearer "+key)
	resp, e := client.Do(r)
	if e != nil {
		t.Fatal(e)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 {
		t.Fatal(resp.StatusCode)
	}
	wrongTransport := &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true, VerifyConnection: func(state tls.ConnectionState) error { return errors.New("pin mismatch") }}}
	defer wrongTransport.CloseIdleConnections()
	wrongClient := &http.Client{Transport: wrongTransport}
	if resp, e = wrongClient.Do(r); e == nil {
		resp.Body.Close()
		t.Fatal("wrong certificate pin accepted")
	}
}
