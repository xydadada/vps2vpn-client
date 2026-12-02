package core

import "testing"

func TestHomeInsideProfile(t *testing.T) {
	const profile = `\\?\C:\Users\Ann`
	for _, c := range []struct {
		home string
		want bool
	}{
		{`\\?\C:\Users\Ann\AppData\Roaming\vps2vpn\vps2vpn`, true},
		{`C:\users\ann\AppData\Roaming\vps2vpn\vps2vpn\`, true},
		{`\\?\C:\Users\Ann`, false},                  // the profile itself
		{`\\?\C:\Users\Anna\AppData\Roaming`, false}, // a sibling sharing the prefix
		{`\\?\C:\Windows\System32\config`, false},    // where a junction would lead
		{`\\?\C:\Users\Bob\AppData\Roaming`, false},
		{``, false},
	} {
		if got := homeInsideProfile(c.home, profile); got != c.want {
			t.Errorf("homeInsideProfile(%q) = %v, want %v", c.home, got, c.want)
		}
	}
	if homeInsideProfile(`\\?\C:\Users\Ann\x`, ``) {
		t.Error("an unknown profile accepted a home")
	}
}

func TestNormalizeWindowsPath(t *testing.T) {
	for in, want := range map[string]string{
		`\\?\UNC\server\share\dir\`: `\\server\share\dir`,
		`\\?\C:\`:                   `c:\`,
		`C:/Users/Ann/`:             `c:\users\ann`,
	} {
		if got := normalizeWindowsPath(in); got != want {
			t.Errorf("normalizeWindowsPath(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestAcceptedHomeOwner(t *testing.T) {
	const caller = "S-1-5-21-1-2-3-1001"
	if !acceptedHomeOwner("s-1-5-21-1-2-3-1001", caller) || !acceptedHomeOwner(administratorsSID, caller) {
		t.Fatal("the caller or Administrators was refused")
	}
	for _, owner := range []string{"S-1-5-18", "S-1-5-21-1-2-3-1002", "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464", ""} {
		if acceptedHomeOwner(owner, caller) {
			t.Errorf("owner %s was accepted", owner)
		}
	}
}
