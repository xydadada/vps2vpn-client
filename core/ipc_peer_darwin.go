//go:build darwin

package core

import (
	"bytes"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"

	"golang.org/x/sys/unix"
)

func runsPrivileged() bool {
	return os.Geteuid() == 0
}

// verifyPrivilegedIPCHost covers the setuid Core. macOS has no pidfd, so the PID the socket
// recorded is checked as is.
func verifyPrivilegedIPCHost(c net.Conn) error {
	unixConn, ok := c.(*net.UnixConn)
	if !ok {
		return errors.New("a privileged Core accepts only a Unix socket host")
	}
	raw, err := unixConn.SyscallConn()
	if err != nil {
		return err
	}
	var cred *unix.Xucred
	var pid int
	var credErr, pidErr error
	if err := raw.Control(func(fd uintptr) {
		cred, credErr = unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
		pid, pidErr = unix.GetsockoptInt(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERPID)
	}); err != nil {
		return err
	}
	if credErr != nil {
		return fmt.Errorf("read the peer credentials: %w", credErr)
	}
	if pidErr != nil || pid <= 0 {
		return fmt.Errorf("read the peer PID: %v", pidErr)
	}
	if cred.Uid != uint32(os.Getuid()) {
		return fmt.Errorf("the IPC host runs as UID %d, not as the app user %d", cred.Uid, os.Getuid())
	}
	path, err := processPath(pid)
	if err != nil {
		return fmt.Errorf("read the IPC host executable: %w", err)
	}
	host, err := os.Stat(path)
	if err != nil {
		return fmt.Errorf("read the IPC host executable: %w", err)
	}
	core, err := os.Executable()
	if err != nil {
		return fmt.Errorf("find this Core executable: %w", err)
	}
	return checkHostExecutable(core, filepath.Base(path), host)
}

// processPath reads the executable path from kern.procargs2: an int32 argc, then the path.
func processPath(pid int) (string, error) {
	data, err := unix.SysctlRaw("kern.procargs2", pid)
	if err != nil {
		return "", err
	}
	if len(data) < 4 {
		return "", errors.New("short process arguments")
	}
	path := data[4:]
	if end := bytes.IndexByte(path, 0); end >= 0 {
		path = path[:end]
	}
	if len(path) == 0 {
		return "", errors.New("empty process path")
	}
	return string(path), nil
}
