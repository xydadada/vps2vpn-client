//go:build linux && !android

package core

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"

	"golang.org/x/sys/unix"
)

func runsPrivileged() bool {
	return os.Geteuid() == 0
}

// verifyPrivilegedIPCHost reads the socket's peer credentials, which the kernel recorded when the
// host called listen(), and pins that process with a pidfd: SO_PEERPIDFD where the kernel has it
// (6.5 and later), else pidfd_open on the recorded PID. The pidfd must still name a live process
// once the checks are done, so a PID that the host freed and another process took is refused.
func verifyPrivilegedIPCHost(c net.Conn) error {
	unixConn, ok := c.(*net.UnixConn)
	if !ok {
		return errors.New("a privileged Core accepts only a Unix socket host")
	}
	raw, err := unixConn.SyscallConn()
	if err != nil {
		return err
	}
	var cred *unix.Ucred
	var credErr error
	pidfd := -1
	if err := raw.Control(func(fd uintptr) {
		cred, credErr = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
		if peer, err := unix.GetsockoptInt(int(fd), unix.SOL_SOCKET, unix.SO_PEERPIDFD); err == nil {
			pidfd = peer
		}
	}); err != nil {
		return err
	}
	if credErr != nil {
		return fmt.Errorf("read the peer credentials: %w", credErr)
	}
	if cred.Pid <= 0 {
		return errors.New("the IPC host has no process in this PID namespace")
	}
	if pidfd < 0 {
		if pidfd, err = unix.PidfdOpen(int(cred.Pid), 0); err != nil {
			return fmt.Errorf("pin the IPC host process: %w", err)
		}
	}
	defer unix.Close(pidfd)

	if cred.Uid != uint32(os.Getuid()) {
		return fmt.Errorf("the IPC host runs as UID %d, not as the app user %d", cred.Uid, os.Getuid())
	}
	proc := "/proc/" + strconv.Itoa(int(cred.Pid))
	status, err := os.ReadFile(proc + "/status")
	if err != nil {
		return fmt.Errorf("read the IPC host status: %w", err)
	}
	if tracer, ok := tracerPID(string(status)); !ok || tracer != "0" {
		return errors.New("the IPC host is being traced")
	}
	link, err := os.Readlink(proc + "/exe")
	if err != nil {
		return fmt.Errorf("read the IPC host executable: %w", err)
	}
	host, err := os.Stat(proc + "/exe")
	if err != nil {
		return fmt.Errorf("read the IPC host executable: %w", err)
	}
	core, err := os.Executable()
	if err != nil {
		return fmt.Errorf("find this Core executable: %w", err)
	}
	if err := checkHostExecutable(core, filepath.Base(link), host); err != nil {
		return err
	}
	if err := unix.PidfdSendSignal(pidfd, 0, nil, 0); err != nil {
		return fmt.Errorf("the IPC host exited during the check: %w", err)
	}
	return nil
}
