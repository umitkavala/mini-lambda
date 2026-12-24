package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"time"
)

// serve handles requests until ctx is done. It then stops accepting
// connections and gives running requests up to limit to finish.
func serve(ctx context.Context, ln net.Listener, h http.Handler, limit time.Duration) error {
	srv := &http.Server{Handler: h, ReadHeaderTimeout: 5 * time.Second}

	failed := make(chan error, 1)
	go func() { failed <- srv.Serve(ln) }()

	select {
	case err := <-failed:
		return fmt.Errorf("serve: %w", err)
	case <-ctx.Done():
	}

	drainCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), limit)
	defer cancel()
	if err := srv.Shutdown(drainCtx); err != nil {
		return errors.Join(fmt.Errorf("drain running requests: %w", err), srv.Close())
	}
	return nil
}
