package ipc

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"time"
)

type Bridge interface {
	Call(context.Context, map[string]any) (map[string]any, error)
}
type Client struct{ Path string }

func (c Client) Call(ctx context.Context, body map[string]any) (map[string]any, error) {
	conn, e := (&net.Dialer{}).DialContext(ctx, "unix", c.Path)
	if e != nil {
		return nil, errors.New("menu bridge unavailable")
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	deadline := time.Now().Add(5 * time.Second)
	if d, ok := ctx.Deadline(); ok {
		deadline = d
	}
	conn.SetDeadline(deadline)
	if e = json.NewEncoder(conn).Encode(body); e != nil {
		return nil, e
	}
	var r struct {
		OK    bool           `json:"ok"`
		Data  map[string]any `json:"data"`
		Error string         `json:"error"`
	}
	if e = json.NewDecoder(io.LimitReader(conn, 65536)).Decode(&r); e != nil {
		return nil, e
	}
	if !r.OK {
		return nil, errors.New(r.Error)
	}
	return r.Data, nil
}
func ServeAdmin(ctx context.Context, path string, handler func(map[string]any) (any, error)) error {
	// Refuse to replace a live server. Only clean our own stale socket.
	if c, e := net.DialTimeout("unix", path, 200*time.Millisecond); e == nil {
		c.Close()
		return errors.New("admin socket already in use")
	}
	if st, e := os.Lstat(path); e == nil {
		if st.Mode()&os.ModeSocket == 0 {
			return errors.New("admin socket path is not a socket")
		}
		if e = os.Remove(path); e != nil {
			return e
		}
	}
	l, e := net.Listen("unix", path)
	if e != nil {
		return e
	}
	if e = os.Chmod(path, 0600); e != nil {
		l.Close()
		return e
	}
	go func() { <-ctx.Done(); l.Close(); os.Remove(path) }()
	go func() {
		for {
			conn, e := l.Accept()
			if e != nil {
				return
			}
			go func() {
				defer conn.Close()
				conn.SetDeadline(time.Now().Add(5 * time.Second))
				if !sameUser(conn) {
					return
				}
				var b map[string]any
				if e := json.NewDecoder(&limitedReader{r: conn, left: 65536}).Decode(&b); e != nil {
					return
				}
				v, e := handler(b)
				if e != nil {
					json.NewEncoder(conn).Encode(map[string]any{"ok": false, "error": e.Error()})
				} else {
					json.NewEncoder(conn).Encode(map[string]any{"ok": true, "data": v})
				}
			}()
		}
	}()
	return nil
}

type limitedReader struct {
	r    net.Conn
	left int
}

func (l *limitedReader) Read(p []byte) (int, error) {
	if l.left <= 0 {
		return 0, errors.New("too large")
	}
	if len(p) > l.left {
		p = p[:l.left]
	}
	n, e := l.r.Read(p)
	l.left -= n
	return n, e
}
