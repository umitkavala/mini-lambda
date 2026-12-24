// Package domain holds the types and interfaces shared by the other packages.
package domain

// BuildInfo identifies the build that is running.
type BuildInfo struct {
	Commit    string `json:"commit"`
	BuildTime string `json:"build_time"`
}
