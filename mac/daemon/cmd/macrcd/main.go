package main

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"flag"
	"log"
	"macrc/internal/api"
	"macrc/internal/auth"
	"macrc/internal/ipc"
	"macrc/internal/quotas"
	"macrc/internal/sys"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"
	"time"
)

func main() {
	home, _ := os.UserHomeDir()
	dir := flag.String("data-dir", filepath.Join(home, "Library", "Application Support", "macRC"), "private state directory")
	port := flag.Int("port", 8443, "HTTPS port")
	socket := flag.String("socket", "/tmp/macrc.sock", "Swift bridge socket")
	checkQuotas := flag.Bool("check-quotas", false, "read provider quotas and exit without starting the host")
	parentPID := flag.Int("parent-pid", 0, "exit when the owning menu process disappears (0 for standalone)")
	agyDirectory := flag.String("agy-workdir", os.Getenv("MACRC_AGY_WORKDIR"), "already trusted Antigravity quota workspace")
	flag.Parse()
	if *checkQuotas {
		if e := os.MkdirAll(*dir, 0700); e != nil {
			log.Fatal(e)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		q := quotas.New(*dir, home)
		q.AntigravityDirectory = *agyDirectory
		q.Refresh(ctx, true)
		if e := json.NewEncoder(os.Stdout).Encode(q.Snapshot()); e != nil {
			log.Fatal(e)
		}
		return
	}
	if *port < 1 || *port > 65535 {
		log.Fatal("invalid port")
	}
	store, e := auth.Open(*dir)
	if e != nil {
		log.Fatal(e)
	}
	cert, fingerprint, e := auth.Certificate(*dir)
	if e != nil {
		log.Fatal(e)
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if *parentPID != 0 {
		if *parentPID <= 1 || os.Getppid() != *parentPID {
			log.Fatal("owning menu process does not match parent")
		}
		go monitorParent(ctx, *parentPID, os.Getppid, cancel, 500*time.Millisecond)
	}
	q := quotas.New(*dir, home)
	q.AntigravityDirectory = *agyDirectory
	s := api.New(ctx, store, ipc.Client{Path: *socket}, q)
	s.Fingerprint = fingerprint
	e = ipc.ServeAdmin(ctx, filepath.Join(*dir, "admin.sock"), func(b map[string]any) (any, error) {
		switch b["type"] {
		case "info":
			return map[string]any{"fingerprint": fingerprint, "port": *port, "network": sys.Interfaces()}, nil
		case "keys.list":
			return map[string]any{"keys": store.List()}, nil
		case "keys.create":
			label, ok := b["label"].(string)
			if !ok || len(label) < 1 || len(label) > 100 {
				return nil, errors.New("label must contain 1–100 characters")
			}
			d, t, e := store.Issue(label, "api_key")
			return map[string]any{"key": d, "token": t}, e
		case "keys.revoke":
			id, _ := b["id"].(string)
			return map[string]any{"revoked": id}, store.Revoke(id)
		default:
			return nil, errors.New("unknown admin operation")
		}
	})
	if e != nil {
		log.Fatal(e)
	}
	server := &http.Server{Addr: ":" + strconv.Itoa(*port), Handler: s.Handler(), TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}}, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 8192}
	s.Run()
	go func() {
		<-ctx.Done()
		stop, c := context.WithTimeout(context.Background(), 3*time.Second)
		defer c()
		server.Shutdown(stop)
	}()
	log.Printf("macRC HTTPS :%d; certificate SHA-256 %s", *port, fingerprint)
	if e = server.ListenAndServeTLS("", ""); e != nil && e != http.ErrServerClosed {
		log.Fatal(e)
	}
}

func monitorParent(ctx context.Context, expected int, current func() int, stop context.CancelFunc, interval time.Duration) {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if current() != expected {
				stop()
				return
			}
		}
	}
}
