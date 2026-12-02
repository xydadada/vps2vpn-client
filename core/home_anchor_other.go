//go:build !windows

package core

// anchorHome: see home_anchor_windows.go. Elsewhere the Core runs as the app user, or a setuid Core
// checks ownership itself (ownership_unix.go).
func anchorHome(string) error { return nil }
