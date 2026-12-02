package core

import "strings"

// homeOwnerSIDEnv names the account the Windows Helper started this Core for (#307). The Helper sets
// it on the Core it launches as LocalSystem; a Core the app runs itself has no such variable and runs
// as the app user, so its home needs no anchoring.
const homeOwnerSIDEnv = "VPS2VPN_CORE_OWNER_SID"

// administratorsSID owns a folder that was created while the app ran elevated once.
const administratorsSID = "S-1-5-32-544"

// normalizeWindowsPath turns a path or a final path name (`\\?\C:\…`, `\\?\UNC\…`) into a
// comparable form: no long-path prefix, backslashes, no trailing separator, lower case.
func normalizeWindowsPath(path string) string {
	path = strings.ReplaceAll(path, "/", `\`)
	switch {
	case strings.HasPrefix(path, `\\?\UNC\`):
		path = `\\` + path[len(`\\?\UNC\`):]
	case strings.HasPrefix(path, `\\?\`):
		path = path[len(`\\?\`):]
	}
	for len(path) > 3 && strings.HasSuffix(path, `\`) {
		path = path[:len(path)-1]
	}
	return strings.ToLower(path)
}

// homeInsideProfile says whether home, as the file system resolved it, is the profile or a folder
// below it. Both arguments are final path names, so a junction anywhere on the way already shows.
func homeInsideProfile(home, profile string) bool {
	home, profile = normalizeWindowsPath(home), normalizeWindowsPath(profile)
	if profile == "" || home == "" {
		return false
	}
	return home != profile && strings.HasPrefix(home, profile+`\`)
}

// acceptedHomeOwner says whether the folder's owner may be the caller's home: the caller itself, or
// Administrators for a folder made while the app once ran elevated.
func acceptedHomeOwner(owner, caller string) bool {
	return strings.EqualFold(owner, caller) || owner == administratorsSID
}
