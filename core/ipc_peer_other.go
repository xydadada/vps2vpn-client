//go:build !android && !windows && !linux && !darwin

package core

import (
	"errors"
	"net"
	"os"
)

func runsPrivileged() bool {
	return os.Geteuid() == 0
}

// No peer identity is read on this platform, so a privileged Core refuses every host.
func verifyPrivilegedIPCHost(net.Conn) error {
	return errors.New("this platform cannot identify the IPC host")
}
