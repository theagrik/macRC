package api

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"regexp"
	"sync"
	"time"
)

// A request keeps its ID across interface retries. In-flight results are shared;
// an acknowledgement lost after execution must not repeat a power/input action.
type replay struct {
	requestHash [32]byte
	status      int
	header      http.Header
	body        []byte
	done        chan struct{}
	created     time.Time
}
type replays struct {
	mu      sync.Mutex
	entries map[string]*replay
}

var requestID = regexp.MustCompile(`^[A-Za-z0-9_-]{8,128}$`)

type bufferedReply struct {
	header http.Header
	code   int
	bytes.Buffer
}

func (b *bufferedReply) Header() http.Header { return b.header }
func (b *bufferedReply) WriteHeader(n int) {
	if b.code == 0 {
		b.code = n
	}
}
func (b *bufferedReply) Write(p []byte) (int, error) {
	if b.code == 0 {
		b.code = 200
	}
	return b.Buffer.Write(p)
}
func (s *Server) withReplay(w http.ResponseWriter, r *http.Request, next http.HandlerFunc) {
	id := r.Header.Get("X-Request-ID")
	if r.Method != "POST" || id == "" {
		next(w, r)
		return
	}
	if !requestID.MatchString(id) {
		fail(w, 400, errors.New("invalid request ID"))
		return
	}
	body, e := io.ReadAll(r.Body)
	if e != nil {
		fail(w, 413, errors.New("request too large"))
		return
	}
	r.Body = io.NopCloser(bytes.NewReader(body))
	tokenHash := sha256.Sum256([]byte(token(r)))
	key := hex.EncodeToString(tokenHash[:]) + ":" + id
	requestHash := sha256.Sum256(append([]byte(r.URL.RequestURI()+"\n"), body...))
	s.replays.mu.Lock()
	if s.replays.entries == nil {
		s.replays.entries = map[string]*replay{}
	}
	for k, v := range s.replays.entries {
		if time.Since(v.created) > 2*time.Minute {
			select {
			case <-v.done:
				delete(s.replays.entries, k)
			default:
			}
		}
	}
	if old := s.replays.entries[key]; old != nil {
		s.replays.mu.Unlock()
		if old.requestHash != requestHash {
			fail(w, 409, errors.New("request ID reused for a different action"))
			return
		}
		select {
		case <-old.done:
			copyReply(w, old)
		case <-r.Context().Done():
		}
		return
	}
	if len(s.replays.entries) >= 256 {
		s.replays.mu.Unlock()
		fail(w, 429, errors.New("too many recent commands; retry shortly"))
		return
	}
	saved := &replay{requestHash: requestHash, done: make(chan struct{}), created: time.Now()}
	s.replays.entries[key] = saved
	s.replays.mu.Unlock()
	buffered := &bufferedReply{header: make(http.Header)}
	next(buffered, r)
	if buffered.code == 0 {
		buffered.code = 200
	}
	saved.status = buffered.code
	saved.header = buffered.header.Clone()
	saved.body = append([]byte(nil), buffered.Bytes()...)
	close(saved.done)
	copyReply(w, saved)
}
func copyReply(w http.ResponseWriter, v *replay) {
	for k, values := range v.header {
		w.Header()[k] = values
	}
	w.WriteHeader(v.status)
	w.Write(v.body)
}
