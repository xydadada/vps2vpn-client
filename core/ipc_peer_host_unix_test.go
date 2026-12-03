//go:build !android && !windows

package core

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func listenTestIPCHost(address string) (net.Listener, error) {
	return net.Listen("unix", address)
}

func testIPCAddress(t *testing.T, suffix string) string {
	// Short, because a socket path is limited to about 100 bytes.
	dir, err := os.MkdirTemp("", "ipc")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return filepath.Join(dir, suffix+".sock")
}
