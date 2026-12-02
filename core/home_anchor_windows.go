//go:build windows

package core

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	homeAnchorMu     sync.Mutex
	homeAnchorHandle windows.Handle
)

// anchorHome checks the home directory the app asked for against the account the Helper started
// this Core for (#307). The Helper runs the Core as LocalSystem, so without this any process of the
// same user could point the home at another folder and read files there with SYSTEM rights.
//
// The folder is opened without following a final reparse point and must be a plain directory, owned
// by the caller (or by Administrators, for a folder made while the app once ran elevated). Its final
// path name must be the path asked for, so no junction or link sits anywhere on the way, and it must
// lie in the caller's profile. The handle stays open, without delete sharing, so neither the folder
// nor a folder above it can be renamed or swapped while this Core uses it.
func anchorHome(home string) error {
	caller := os.Getenv(homeOwnerSIDEnv)
	if caller == "" {
		return nil
	}
	if !filepath.IsAbs(home) {
		return errors.New("the home directory is not an absolute path")
	}
	handle, err := openDirectoryNoFollow(home)
	if err != nil {
		return fmt.Errorf("open the home directory: %w", err)
	}
	keep := false
	defer func() {
		if !keep {
			_ = windows.CloseHandle(handle)
		}
	}()
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(handle, &info); err != nil {
		return fmt.Errorf("read the home directory: %w", err)
	}
	if info.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY == 0 ||
		info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errors.New("the home directory is a link or not a directory")
	}
	final, err := finalPathName(handle)
	if err != nil {
		return fmt.Errorf("resolve the home directory: %w", err)
	}
	if normalizeWindowsPath(final) != normalizeWindowsPath(filepath.Clean(home)) {
		return errors.New("a link or junction leads to the home directory")
	}
	owner, err := handleOwner(handle)
	if err != nil {
		return fmt.Errorf("read the home directory owner: %w", err)
	}
	if !acceptedHomeOwner(owner, caller) {
		return fmt.Errorf("the home directory belongs to %s, not to the app user", owner)
	}
	profile, err := profileFinalPath(caller)
	if err != nil {
		return fmt.Errorf("find the app user's profile: %w", err)
	}
	if !homeInsideProfile(final, profile) {
		return errors.New("the home directory is outside the app user's profile")
	}
	homeAnchorMu.Lock()
	if homeAnchorHandle != 0 {
		_ = windows.CloseHandle(homeAnchorHandle)
	}
	homeAnchorHandle = handle
	homeAnchorMu.Unlock()
	keep = true
	return nil
}

func openDirectoryNoFollow(path string) (windows.Handle, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	return windows.CreateFile(name,
		windows.FILE_LIST_DIRECTORY|windows.READ_CONTROL|windows.FILE_READ_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, // no FILE_SHARE_DELETE: pins the path
		nil, windows.OPEN_EXISTING,
		windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
}

func finalPathName(handle windows.Handle) (string, error) {
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n, err := windows.GetFinalPathNameByHandle(handle, &buf[0], uint32(len(buf)), 0) // FILE_NAME_NORMALIZED
	if err != nil {
		return "", err
	}
	if int(n) >= len(buf) {
		return "", errors.New("the path is too long")
	}
	return windows.UTF16ToString(buf[:n]), nil
}

func handleOwner(handle windows.Handle) (string, error) {
	sd, err := windows.GetSecurityInfo(handle, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION)
	if err != nil {
		return "", err
	}
	owner, _, err := sd.Owner()
	if err != nil {
		return "", err
	}
	if owner == nil {
		return "", errors.New("no owner")
	}
	return owner.String(), nil
}

// profileFinalPath is the caller's profile folder as the file system resolves it.
func profileFinalPath(sid string) (string, error) {
	if _, err := windows.StringToSid(sid); err != nil {
		return "", err
	}
	key, err := registry.OpenKey(registry.LOCAL_MACHINE,
		`SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\`+sid, registry.QUERY_VALUE)
	if err != nil {
		return "", err
	}
	defer key.Close()
	raw, _, err := key.GetStringValue("ProfileImagePath")
	if err != nil {
		return "", err
	}
	path, err := registry.ExpandString(raw)
	if err != nil {
		return "", err
	}
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return "", err
	}
	handle, err := windows.CreateFile(name, windows.FILE_READ_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
		nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return "", err
	}
	defer windows.CloseHandle(handle)
	return finalPathName(handle)
}
