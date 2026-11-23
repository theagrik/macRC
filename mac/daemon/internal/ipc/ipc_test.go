package ipc

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPrivateAdminSocketAndPeer(t *testing.T) {
	dir, e := os.MkdirTemp("", "mr-")
	if e != nil {
		t.Fatal(e)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "s")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	e = ServeAdmin(ctx, path, func(b map[string]any) (any, error) { return map[string]any{"received": b["type"]}, nil })
	if e != nil {
		t.Fatal(e)
	}
	st, e := os.Stat(path)
	if e != nil || st.Mode().Perm() != 0600 {
		t.Fatal("admin socket is not private")
	}
	reply, e := (Client{Path: path}).Call(ctx, map[string]any{"type": "fixture"})
	if e != nil || reply["received"] != "fixture" {
		t.Fatal("same-user IPC failed", e)
	}
	if e = ServeAdmin(ctx, path, func(map[string]any) (any, error) { return nil, nil }); e == nil {
		t.Fatal("live admin socket replaced")
	}
}
func TestBridgeCancellationClosesRead(t *testing.T) {
	dir, _ := os.MkdirTemp("", "mr-")
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "s")
	listener, e := net.Listen("unix", path)
	if e != nil {
		t.Fatal(e)
	}
	defer listener.Close()
	accepted := make(chan net.Conn, 1)
	go func() {
		c, e := listener.Accept()
		if e == nil {
			accepted <- c
		}
	}()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() { _, e := (Client{Path: path}).Call(ctx, map[string]any{"type": "fixture"}); done <- e }()
	conn := <-accepted
	defer conn.Close()
	cancel()
	select {
	case e := <-done:
		if e == nil {
			t.Fatal("canceled call succeeded")
		}
	case <-time.After(time.Second):
		t.Fatal("cancellation left a blocked IPC read")
	}
}
