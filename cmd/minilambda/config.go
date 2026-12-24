package main

import (
	"fmt"
	"net/netip"
)

const defaultAddr = "127.0.0.1:8080"

// listenAddr validates the configured address. The control API has no
// authentication, so it must never listen beyond the local machine.
func listenAddr(configured string) (string, error) {
	if configured == "" {
		return defaultAddr, nil
	}
	addr, err := netip.ParseAddrPort(configured)
	if err != nil {
		return "", fmt.Errorf("MINILAMBDA_ADDR must be a loopback IP and port: %w", err)
	}
	if !addr.Addr().IsLoopback() {
		return "", fmt.Errorf("MINILAMBDA_ADDR must be a loopback address, got %q", configured)
	}
	return configured, nil
}
