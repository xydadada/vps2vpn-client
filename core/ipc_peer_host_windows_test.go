//go:build windows

package core

import (
	"net"
	"testing"

	"github.com/Microsoft/go-winio"
)

// The app's Rust host uses the default pipe security too, so SYSTEM and the user can open it.
func listenTestIPCHost(address string) (net.Listener, error) {
	return winio.ListenPipe(address, nil)
}

func testIPCAddress(_ *testing.T, suffix string) string {
	return `\\.\pipe\vps2vpn-test-` + suffix
}
