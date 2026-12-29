// Command fixture supports the deploy script tests. "fixture registry" is a
// read-only image registry; "fixture serve" is the fake service inside its
// images. Every image holds this same binary and differs only in its settings.
package main

import (
	"archive/tar"
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path"
	"runtime"
	"strings"
	"syscall"
	"time"
)

const (
	manifestType = "application/vnd.oci.image.manifest.v1+json"
	configType   = "application/vnd.oci.image.config.v1+json"
	layerType    = "application/vnd.oci.image.layer.v1.tar"

	// Longer than the 10 seconds "docker stop" allows by default.
	slowStop = 11 * time.Second
)

type settings struct{ commit, mode string }

var images = map[string]settings{
	"v1":        {strings.Repeat("1", 40), "good"},
	"v2":        {strings.Repeat("2", 40), "good"},
	"unhealthy": {strings.Repeat("a", 40), "unhealthy"},
	"crash":     {strings.Repeat("b", 40), "crash"},
	"hang":      {strings.Repeat("c", 40), "hang"},
	"slowstop":  {strings.Repeat("d", 40), "slowstop"},
}

func main() {
	if len(os.Args) != 2 {
		log.Fatal("usage: fixture registry|serve")
	}
	var err error
	switch os.Args[1] {
	case "registry":
		err = registry()
	case "serve":
		err = serve(settings{os.Getenv("FIXTURE_COMMIT"), os.Getenv("FIXTURE_MODE")})
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	log.Fatal(err)
}

func serve(s settings) error {
	if s.mode == "crash" {
		return errors.New("crashing on purpose")
	}
	if err := recordStart(s.commit); err != nil {
		log.Print(err) // The tests notice the missing record.
	}
	http.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		switch s.mode {
		case "unhealthy":
			w.WriteHeader(http.StatusInternalServerError)
		case "hang":
			<-r.Context().Done()
		default:
			reply(w, map[string]string{"status": "ok"})
		}
	})
	http.HandleFunc("/version", func(w http.ResponseWriter, _ *http.Request) {
		reply(w, map[string]string{"commit": s.commit, "build_time": "2026-01-01T00:00:00Z"})
	})

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM)
	go func() {
		<-stop
		if s.mode == "slowstop" {
			time.Sleep(slowStop)
		}
		os.Exit(0)
	}()
	return http.ListenAndServe(os.Getenv("MINILAMBDA_ADDR"), nil)
}

// recordStart adds the commit to a file in the data folder. The tests run in
// parallel, so the file is named after the port.
func recordStart(commit string) error {
	_, port, err := net.SplitHostPort(os.Getenv("MINILAMBDA_ADDR"))
	if err != nil {
		return err
	}
	name := path.Join(os.Getenv("MINILAMBDA_DATA_DIR"), "started-"+port)
	f, err := os.OpenFile(name, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(f, commit)
	return errors.Join(err, f.Close())
}

func reply(w http.ResponseWriter, body map[string]string) {
	w.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(w).Encode(body); err != nil {
		log.Print(err)
	}
}

func registry() error {
	layer, err := binaryLayer()
	if err != nil {
		return err
	}
	blobs := map[string][]byte{digest(layer): layer}
	for name, s := range images {
		manifest, err := addImage(blobs, layer, s)
		if err != nil {
			return err
		}
		http.HandleFunc("/digest/"+name, func(w http.ResponseWriter, _ *http.Request) {
			fmt.Fprint(w, manifest)
		})
	}
	http.HandleFunc("/v2/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/v2/" {
			return
		}
		name := path.Base(r.URL.Path)
		blob, ok := blobs[name]
		if !ok {
			http.NotFound(w, r)
			return
		}
		contentType := "application/octet-stream"
		if strings.Contains(r.URL.Path, "/manifests/") {
			contentType = manifestType
		}
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("Docker-Content-Digest", name)
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(blob))
	})
	return http.ListenAndServe("127.0.0.1:5000", nil)
}

// addImage stores the image's config and manifest and returns its digest.
func addImage(blobs map[string][]byte, layer []byte, s settings) (string, error) {
	config, err := json.Marshal(map[string]any{
		"architecture": runtime.GOARCH,
		"os":           "linux",
		"config": map[string]any{
			"Entrypoint": []string{"/fixture", "serve"},
			"Env":        []string{"FIXTURE_COMMIT=" + s.commit, "FIXTURE_MODE=" + s.mode},
		},
		"rootfs": map[string]any{"type": "layers", "diff_ids": []string{digest(layer)}},
	})
	if err != nil {
		return "", err
	}
	manifest, err := json.Marshal(map[string]any{
		"schemaVersion": 2,
		"mediaType":     manifestType,
		"config":        descriptor(configType, config),
		"layers":        []any{descriptor(layerType, layer)},
	})
	if err != nil {
		return "", err
	}
	blobs[digest(config)] = config
	blobs[digest(manifest)] = manifest
	return digest(manifest), nil
}

func descriptor(mediaType string, blob []byte) map[string]any {
	return map[string]any{"mediaType": mediaType, "digest": digest(blob), "size": len(blob)}
}

func digest(blob []byte) string {
	return fmt.Sprintf("sha256:%x", sha256.Sum256(blob))
}

func binaryLayer() ([]byte, error) {
	self, err := os.Executable()
	if err != nil {
		return nil, err
	}
	binary, err := os.ReadFile(self)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	if err := tw.WriteHeader(&tar.Header{Name: "fixture", Mode: 0o755, Size: int64(len(binary))}); err != nil {
		return nil, err
	}
	if _, err := tw.Write(binary); err != nil {
		return nil, err
	}
	if err := tw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}
