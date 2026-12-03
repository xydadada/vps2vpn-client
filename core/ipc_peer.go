//go:build !android

package core

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
)

// verifyIPCHost runs before the first frame is read: a Core with more rights than its user only
// takes RPCs from the app installed beside it (#299).
//
// The Helper starts the Core as LocalSystem or with an effective UID of 0, and the address it
// dials comes from whoever called the Helper. Any process of the same user can call the Helper,
// so neither the address, the session ID, the socket owner nor the account says the host is the
// app. The check therefore reads the process on the far end of the connection the Core already
// holds, not the address it dialled, so there is no window to swap the endpoint between a check
// and a reconnect. That process must run as the Core's user and run an executable from the
// Core's own directory, which only an administrator or root can write to wherever the Helper
// runs: the Windows Helper refuses a Core whose path a user can change, and the Linux Helper one
// whose directory is not root-owned and closed to writes.
//
// A Core that runs with its user's rights gains nothing from a host and skips the check.
func verifyIPCHost(c net.Conn) error {
	if !runsPrivileged() {
		return nil
	}
	if err := verifyPrivilegedIPCHost(c); err != nil {
		return fmt.Errorf("refused the IPC host: %w", err)
	}
	return nil
}

// checkHostExecutable says whether host, the executable the IPC host runs, is a regular file
// named name in the directory of the Core executable core, other than the Core itself. Files are
// compared by identity, so a path the host shows from another mount namespace, or a link placed
// elsewhere, does not pass for a file in the Core's directory.
func checkHostExecutable(core, name string, host os.FileInfo) error {
	if name == "" || strings.ContainsRune(name, '/') {
		return errors.New("the IPC host executable has no usable name")
	}
	candidate, err := os.Lstat(filepath.Join(filepath.Dir(core), name))
	if err != nil || !candidate.Mode().IsRegular() || !os.SameFile(candidate, host) {
		return errors.New("the IPC host does not run the app installed beside this Core")
	}
	self, err := os.Stat(core)
	if err != nil {
		return fmt.Errorf("read this Core executable: %w", err)
	}
	if os.SameFile(self, host) {
		return errors.New("the IPC host runs the Core executable")
	}
	return nil
}

// windowsHostImageAccepted compares the NT device paths (`\Device\HarddiskVolumeN\…`) of the Core
// and its pipe host. Device paths do not go through drive letters, which a user can remap for
// their own logon session, so a host image under a remapped C: does not pass for the real one.
func windowsHostImageAccepted(core, host string) bool {
	core, host = normalizeWindowsPath(core), normalizeWindowsPath(host)
	coreSlash, hostSlash := strings.LastIndexByte(core, '\\'), strings.LastIndexByte(host, '\\')
	if coreSlash <= 0 || hostSlash <= 0 || hostSlash == len(host)-1 {
		return false
	}
	return core != host && core[:coreSlash] == host[:hostSlash]
}

// tracerPID reads the TracerPid line of /proc/<pid>/status.
func tracerPID(status string) (string, bool) {
	for _, line := range strings.Split(status, "\n") {
		if value, ok := strings.CutPrefix(line, "TracerPid:"); ok {
			return strings.TrimSpace(value), true
		}
	}
	return "", false
}
