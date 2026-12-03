//go:build linux && !android

package core

import (
	"net"
	"path/filepath"
	"strings"
	"testing"
)

// The test binary is both this "Core" and the socket's host, so the whole credential path runs
// and ends at the rule that the Core's own executable is never a host.
func TestVerifyPrivilegedIPCHostReadsTheListeningProcess(t *testing.T) {
	path := filepath.Join(t.TempDir(), "host.sock")
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		if accepted, err := listener.Accept(); err == nil {
			defer accepted.Close()
			_, _ = accepted.Read(make([]byte, 1))
		}
	}()
	client, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()

	err = verifyPrivilegedIPCHost(client)
	if err == nil || !strings.Contains(err.Error(), "Core executable") {
		t.Fatalf("got %v, want the Core-executable refusal", err)
	}
}

func TestVerifyPrivilegedIPCHostRefusesTCP(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	client, err := net.Dial("tcp", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	if err := verifyPrivilegedIPCHost(client); err == nil {
		t.Fatal("a TCP host was accepted")
	}
}
