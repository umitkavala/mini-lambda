// Command minilambda runs the mini-lambda service.
package main

import (
	"context"
	"fmt"
	"log/slog"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/umitkavala/mini-lambda/internal/api"
	"github.com/umitkavala/mini-lambda/internal/domain"
)

const drainLimit = 10 * time.Second

// Set by the Makefile through -ldflags.
var (
	commit    = "unknown"
	buildTime = "unknown"
)

func main() {
	if err := run(); err != nil {
		slog.Error("minilambda stopped", "error", err)
		os.Exit(1)
	}
}

func run() error {
	addr, err := listenAddr(os.Getenv("MINILAMBDA_ADDR"))
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	// After the first signal, let a second one kill the process immediately.
	context.AfterFunc(ctx, stop)

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("listen: %w", err)
	}
	slog.Info("listening", "addr", ln.Addr().String(), "commit", commit)

	build := domain.BuildInfo{Commit: commit, BuildTime: buildTime}
	return serve(ctx, ln, api.NewHandler(build), drainLimit)
}
