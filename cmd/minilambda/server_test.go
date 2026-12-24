package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"testing"
	"time"
)

const testLimit = 5 * time.Second

// slowServer is a running server with one request held inside its handler.
type slowServer struct {
	addr     string
	stop     context.CancelFunc
	release  chan struct{}
	served   chan error
	response chan error
}

func startSlowServer(t *testing.T, limit time.Duration) *slowServer {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	s := &slowServer{
		addr:     ln.Addr().String(),
		stop:     cancel,
		release:  make(chan struct{}),
		served:   make(chan error, 1),
		response: make(chan error, 1),
	}
	entered := make(chan struct{})
	h := http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		close(entered)
		select {
		case <-s.release:
		case <-r.Context().Done():
		}
	})
	go func() { s.served <- serve(ctx, ln, h, limit) }()
	go func() {
		resp, err := http.Get("http://" + s.addr)
		if err == nil {
			err = resp.Body.Close()
		}
		s.response <- err
	}()
	receive(t, entered, "request to reach the handler")
	return s
}

func TestServeDrainsRunningRequest(t *testing.T) {
	s := startSlowServer(t, testLimit)
	s.stop()
	waitRefused(t, s.addr)

	select {
	case err := <-s.served:
		t.Fatalf("serve returned while a request was running: %v", err)
	default:
	}

	close(s.release)
	if err := receive(t, s.response, "response"); err != nil {
		t.Errorf("running request failed: %v", err)
	}
	if err := receive(t, s.served, "serve to return"); err != nil {
		t.Errorf("serve = %v, want nil", err)
	}
}

func TestServeGivesUpAfterDrainLimit(t *testing.T) {
	s := startSlowServer(t, 50*time.Millisecond)
	s.stop()

	if err := receive(t, s.served, "serve to return"); !errors.Is(err, context.DeadlineExceeded) {
		t.Errorf("serve = %v, want deadline exceeded", err)
	}
	if err := receive(t, s.response, "response"); err == nil {
		t.Error("request succeeded, want its connection closed")
	}
}

func TestServeReportsListenerFailure(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	if err := ln.Close(); err != nil {
		t.Fatal(err)
	}
	if err := serve(t.Context(), ln, http.NotFoundHandler(), testLimit); !errors.Is(err, net.ErrClosed) {
		t.Errorf("serve = %v, want net.ErrClosed", err)
	}
}

func waitRefused(t *testing.T, addr string) {
	t.Helper()
	deadline := time.Now().Add(testLimit)
	for time.Now().Before(deadline) {
		conn, err := net.Dial("tcp", addr)
		if err != nil {
			return
		}
		_ = conn.Close() // Only probing whether connections are accepted.
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("new connections are still accepted during shutdown")
}

func receive[T any](t *testing.T, ch <-chan T, what string) T {
	t.Helper()
	select {
	case v := <-ch:
		return v
	case <-time.After(testLimit):
		t.Fatalf("timed out waiting for %s", what)
		panic("unreachable")
	}
}
