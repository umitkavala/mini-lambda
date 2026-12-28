//go:build e2e

// Package e2e tests the real minilambda binary from the outside.
// Run it with "make e2e", which builds the binary and sets MINILAMBDA_BIN.
// "make e2e-remote" runs the tests that need no process of their own against
// the deployed service at MINILAMBDA_URL.
package e2e

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"testing"
	"time"
)

const (
	startLimit = 5 * time.Second
	exitLimit  = 5 * time.Second
)

var client = &http.Client{Timeout: 2 * time.Second}

func TestHealth(t *testing.T) {
	s := startReady(t)

	var body map[string]string
	getJSON(t, s.url+"/health", &body)

	if len(body) != 1 || body["status"] != "ok" {
		t.Errorf(`body = %v, want exactly {"status":"ok"}`, body)
	}
}

func TestVersionReportsCommitAndBuildTime(t *testing.T) {
	head, err := exec.Command("git", "rev-parse", "HEAD").Output()
	if err != nil {
		t.Fatalf("git rev-parse HEAD: %v", err)
	}
	s := startReady(t)

	var body struct {
		Commit    string `json:"commit"`
		BuildTime string `json:"build_time"`
	}
	getJSON(t, s.url+"/version", &body)

	if want := strings.TrimSpace(string(head)); body.Commit != want {
		t.Errorf("commit = %q, want the checked-out commit %q", body.Commit, want)
	}
	built, err := time.Parse(time.RFC3339, body.BuildTime)
	if err != nil {
		t.Fatalf("build_time is not RFC 3339: %v", err)
	}
	if age := time.Since(built); age < -time.Minute || age > time.Hour {
		t.Errorf("build_time = %s, want within the last hour", body.BuildTime)
	}
}

func TestUnknownPathIsNotFound(t *testing.T) {
	s := startReady(t)

	resp, err := client.Get(s.url + "/no-such-path")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusNotFound {
		t.Errorf("status = %d, want 404", resp.StatusCode)
	}
}

func TestStopSignalExitsCleanly(t *testing.T) {
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGINT} {
		t.Run(sig.String(), func(t *testing.T) {
			s := startReady(t)

			if err := s.cmd.Process.Signal(sig); err != nil {
				t.Fatal(err)
			}

			if code := s.waitExit(t); code != 0 {
				t.Errorf("exit code = %d, want 0\noutput:\n%s", code, s.output.String())
			}
		})
	}
}

func TestRefusesNonLoopbackAddress(t *testing.T) {
	for name, host := range map[string]string{
		"all IPv4 interfaces": "0.0.0.0",
		"all IPv6 interfaces": "[::]",
		"empty host":          "",
	} {
		t.Run(name, func(t *testing.T) {
			s := start(t, host+":"+freePort(t))

			if code := s.waitExit(t); code <= 0 {
				t.Errorf("exit code = %d, want a non-zero exit", code)
			}
			// Without this, a crash for any other reason would also pass.
			if out := s.output.String(); !strings.Contains(out, "loopback") {
				t.Errorf("output does not explain the loopback rule:\n%s", out)
			}
		})
	}
}

// service is one running minilambda process.
type service struct {
	cmd    *exec.Cmd
	url    string
	output *bytes.Buffer // Read only after the process has exited.
	exited chan struct{}
}

func start(t *testing.T, addr string) *service {
	t.Helper()
	bin := os.Getenv("MINILAMBDA_BIN")
	if bin == "" {
		t.Fatal("MINILAMBDA_BIN is not set; run make e2e")
	}

	s := &service{
		cmd:    exec.Command(bin),
		url:    "http://" + addr,
		output: &bytes.Buffer{},
		exited: make(chan struct{}),
	}
	s.cmd.Env = append(os.Environ(), "MINILAMBDA_ADDR="+addr)
	s.cmd.Stdout = s.output
	s.cmd.Stderr = s.output
	if err := s.cmd.Start(); err != nil {
		t.Fatalf("start minilambda: %v", err)
	}
	go func() {
		_ = s.cmd.Wait() // The exit code is read from ProcessState.
		close(s.exited)
	}()
	t.Cleanup(func() {
		_ = s.cmd.Process.Kill() // Already exited in most tests.
		<-s.exited
	})
	return s
}

func startReady(t *testing.T) *service {
	t.Helper()
	var s *service
	if url := os.Getenv("MINILAMBDA_URL"); url != "" {
		s = &service{url: url}
	} else {
		s = start(t, "127.0.0.1:"+freePort(t))
	}
	deadline := time.Now().Add(startLimit)
	for time.Now().Before(deadline) {
		select {
		case <-s.exited:
			t.Fatalf("minilambda exited during startup:\n%s", s.output.String())
		default:
		}
		resp, err := client.Get(s.url + "/health")
		if err == nil {
			resp.Body.Close()
			return s
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("minilambda did not answer within %s", startLimit)
	return nil
}

func (s *service) waitExit(t *testing.T) int {
	t.Helper()
	select {
	case <-s.exited:
		return s.cmd.ProcessState.ExitCode()
	case <-time.After(exitLimit):
		t.Fatalf("minilambda was still running after %s", exitLimit)
		return -1
	}
}

func getJSON(t *testing.T, url string, into any) {
	t.Helper()
	resp, err := client.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET %s: status = %d, want 200", url, resp.StatusCode)
	}
	if got := resp.Header.Get("Content-Type"); got != "application/json" {
		t.Errorf("GET %s: Content-Type = %q, want application/json", url, got)
	}
	dec := json.NewDecoder(resp.Body)
	if err := dec.Decode(into); err != nil {
		t.Fatalf("GET %s: decode body: %v", url, err)
	}
	if _, err := dec.Token(); !errors.Is(err, io.EOF) {
		t.Errorf("GET %s: unexpected data after the JSON body", url)
	}
}

func freePort(t *testing.T) string {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	_, port, err := net.SplitHostPort(l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	return port
}
