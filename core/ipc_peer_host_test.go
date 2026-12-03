//go:build !android

package core

import (
	"bufio"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// ipcHostTestEnv turns a copy of the test binary into an IPC host: it listens on the address,
// says "ready", serves one connection until it closes, and exits. Running the copy beside the
// test binary or in another folder is how these tests stand for the app and for an impostor on
// the real OS, with the real named pipe or socket.
const ipcHostTestEnv = "VPS2VPN_TEST_IPC_HOST"

func init() {
	address := os.Getenv(ipcHostTestEnv)
	if address == "" {
		return
	}
	listener, err := listenTestIPCHost(address)
	if err != nil {
		fmt.Println("listen:", err)
		os.Exit(2)
	}
	fmt.Println("ready")
	accepted, err := listener.Accept()
	if err != nil {
		os.Exit(3)
	}
	_, _ = io.Copy(io.Discard, accepted)
	os.Exit(0)
}

func copyFile(t *testing.T, from, to string) {
	t.Helper()
	data, err := os.ReadFile(from)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(to, data, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Remove(to) })
}

// startTestIPCHost runs executable as a host and returns this side of its connection.
func startTestIPCHost(t *testing.T, executable string) net.Conn {
	t.Helper()
	suffix := make([]byte, 8)
	_, _ = rand.Read(suffix)
	address := testIPCAddress(t, hex.EncodeToString(suffix))
	command := exec.Command(executable)
	command.Env = append(os.Environ(), ipcHostTestEnv+"="+address)
	stdout, err := command.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = command.Process.Kill()
		_ = command.Wait()
	})
	ready := make(chan string, 1)
	go func() {
		line, _ := bufio.NewReader(stdout).ReadString('\n')
		ready <- strings.TrimSpace(line)
	}()
	select {
	case line := <-ready:
		if line != "ready" {
			t.Fatalf("host did not start: %q", line)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("host did not start in time")
	}
	conn, err := dial(address)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func hostName() string {
	name := "vps2vpn-test-host"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	return name
}

func TestVerifyPrivilegedIPCHostAcceptsAHostBesideTheCore(t *testing.T) {
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	beside := filepath.Join(filepath.Dir(self), hostName())
	copyFile(t, self, beside)

	conn := startTestIPCHost(t, beside)
	if err := verifyPrivilegedIPCHost(conn); err != nil {
		t.Fatalf("a host beside the Core was refused: %v", err)
	}
}

func TestVerifyPrivilegedIPCHostRefusesAHostElsewhere(t *testing.T) {
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	elsewhere := filepath.Join(t.TempDir(), hostName())
	copyFile(t, self, elsewhere)
	// The same name beside the Core, so only the folder tells them apart.
	copyFile(t, self, filepath.Join(filepath.Dir(self), hostName()))

	conn := startTestIPCHost(t, elsewhere)
	err = verifyPrivilegedIPCHost(conn)
	if err == nil || !strings.Contains(err.Error(), "not") {
		t.Fatalf("a host in another folder was accepted: %v", err)
	}
}
