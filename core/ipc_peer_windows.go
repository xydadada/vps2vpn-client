//go:build windows

package core

import (
	"errors"
	"fmt"
	"net"
	"os"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

var procPeekNamedPipe = windows.NewLazySystemDLL("kernel32.dll").NewProc("PeekNamedPipe")

// runsPrivileged covers the LocalSystem Core the Helper starts and a Core an elevated app ran.
func runsPrivileged() bool {
	return windows.GetCurrentProcessToken().IsElevated()
}

// verifyPrivilegedIPCHost asks the pipe for its server PID and opens that process, which keeps
// the PID from going to another process. The pipe must still be connected after that, so the
// process held open is the one serving it and not a later owner of a freed PID.
func verifyPrivilegedIPCHost(c net.Conn) error {
	withHandle, ok := c.(interface{ Fd() uintptr })
	if !ok {
		return errors.New("a privileged Core accepts only a named pipe host")
	}
	pipe := windows.Handle(withHandle.Fd())
	var pid uint32
	if err := windows.GetNamedPipeServerProcessId(pipe, &pid); err != nil {
		return fmt.Errorf("read the pipe server PID: %w", err)
	}
	process, err := windows.OpenProcess(
		windows.PROCESS_QUERY_LIMITED_INFORMATION|windows.SYNCHRONIZE, false, pid)
	if err != nil {
		return fmt.Errorf("open the IPC host process: %w", err)
	}
	defer windows.CloseHandle(process)
	if err := pipeConnected(pipe); err != nil {
		return fmt.Errorf("the IPC host left during the check: %w", err)
	}
	if event, _ := windows.WaitForSingleObject(process, 0); event != uint32(windows.WAIT_TIMEOUT) {
		return errors.New("the IPC host exited during the check")
	}

	hostSID, err := processSID(process)
	if err != nil {
		return fmt.Errorf("read the IPC host account: %w", err)
	}
	expected := os.Getenv(homeOwnerSIDEnv)
	if expected == "" {
		if expected, err = processSID(windows.CurrentProcess()); err != nil {
			return fmt.Errorf("read this Core account: %w", err)
		}
	}
	if !strings.EqualFold(hostSID, expected) {
		return fmt.Errorf("the IPC host runs as %s, not as the app user %s", hostSID, expected)
	}

	hostImage, err := nativeImagePath(process)
	if err != nil {
		return fmt.Errorf("read the IPC host executable: %w", err)
	}
	coreImage, err := nativeImagePath(windows.CurrentProcess())
	if err != nil {
		return fmt.Errorf("read this Core executable: %w", err)
	}
	if !windowsHostImageAccepted(coreImage, hostImage) {
		return fmt.Errorf("the IPC host %s is not the app installed beside this Core", hostImage)
	}
	return nil
}

func pipeConnected(pipe windows.Handle) error {
	var available uint32
	ok, _, err := procPeekNamedPipe.Call(uintptr(pipe), 0, 0, 0,
		uintptr(unsafe.Pointer(&available)), 0)
	if ok == 0 {
		return err
	}
	return nil
}

func processSID(process windows.Handle) (string, error) {
	var token windows.Token
	if err := windows.OpenProcessToken(process, windows.TOKEN_QUERY, &token); err != nil {
		return "", err
	}
	defer token.Close()
	user, err := token.GetTokenUser()
	if err != nil {
		return "", err
	}
	return user.User.Sid.String(), nil
}

// nativeImagePath returns the image path as an NT device path, which drive-letter mappings of
// the host's logon session cannot redirect.
func nativeImagePath(process windows.Handle) (string, error) {
	buffer := make([]uint16, windows.MAX_LONG_PATH)
	size := uint32(len(buffer))
	if err := windows.QueryFullProcessImageName(process, windows.PROCESS_NAME_NATIVE, &buffer[0], &size); err != nil {
		return "", err
	}
	return windows.UTF16ToString(buffer[:size]), nil
}
