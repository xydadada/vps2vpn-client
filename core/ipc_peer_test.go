//go:build !android

package core

import (
	"os"
	"path/filepath"
	"testing"
)

func writeExecutable(t *testing.T, path string) os.FileInfo {
	t.Helper()
	if err := os.WriteFile(path, []byte("x"), 0o755); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return info
}

func TestCheckHostExecutableAcceptsTheAppBesideTheCore(t *testing.T) {
	dir := t.TempDir()
	core := filepath.Join(dir, "vps2vpnCore")
	writeExecutable(t, core)
	app := writeExecutable(t, filepath.Join(dir, "vps2vpn"))

	if err := checkHostExecutable(core, "vps2vpn", app); err != nil {
		t.Fatalf("app beside the Core refused: %v", err)
	}
}

func TestCheckHostExecutableRefusesOtherHosts(t *testing.T) {
	dir := t.TempDir()
	core := filepath.Join(dir, "vps2vpnCore")
	self := writeExecutable(t, core)
	writeExecutable(t, filepath.Join(dir, "vps2vpn"))
	elsewhere := t.TempDir()
	// Same name, other directory: what a fake app in /tmp, or a path shown from another mount
	// namespace, looks like.
	impostor := writeExecutable(t, filepath.Join(elsewhere, "vps2vpn"))
	if err := os.Symlink(filepath.Join(elsewhere, "vps2vpn"), filepath.Join(dir, "linked")); err != nil {
		t.Fatal(err)
	}

	cases := map[string]struct {
		name string
		host os.FileInfo
	}{
		"same name elsewhere":      {"vps2vpn", impostor},
		"link in the Core folder":  {"linked", impostor},
		"the Core itself":          {"vps2vpnCore", self},
		"missing from Core folder": {"absent", impostor},
		"name with a path":         {"../vps2vpn", impostor},
		"empty name":               {"", impostor},
	}
	for label, tc := range cases {
		if err := checkHostExecutable(core, tc.name, tc.host); err == nil {
			t.Errorf("%s: accepted", label)
		}
	}
}

func TestWindowsHostImageAccepted(t *testing.T) {
	core := `\Device\HarddiskVolume3\Program Files\vps2vpn\vps2vpnCore.exe`
	cases := map[string]bool{
		`\Device\HarddiskVolume3\Program Files\vps2vpn\vps2vpn.exe`:       true,
		`\Device\HarddiskVolume3\PROGRAM FILES\VPS2VPN\vps2vpn.exe`:       true,
		`\Device\HarddiskVolume3\Program Files\vps2vpn\vps2vpnCore.exe`:   false,
		`\Device\HarddiskVolume4\Program Files\vps2vpn\vps2vpn.exe`:       false,
		`\Device\HarddiskVolume3\Program Files\vps2vpn\sub\vps2vpn.exe`:   false,
		`\Device\HarddiskVolume3\Users\me\AppData\Local\Temp\vps2vpn.exe`: false,
		`\Device\HarddiskVolume3\Program Files\vps2vpn-evil\vps2vpn.exe`:  false,
		`\Device\HarddiskVolume3\Program Files\vps2vpn\`:                  false,
		``: false,
	}
	for host, want := range cases {
		if got := windowsHostImageAccepted(core, host); got != want {
			t.Errorf("%q: got %v, want %v", host, got, want)
		}
	}
}

func TestTracerPID(t *testing.T) {
	if value, ok := tracerPID("Name:\tvps2vpn\nTracerPid:\t0\nUid:\t1000\n"); !ok || value != "0" {
		t.Fatalf("untraced: %q %v", value, ok)
	}
	if value, ok := tracerPID("TracerPid:\t4242\n"); !ok || value != "4242" {
		t.Fatalf("traced: %q %v", value, ok)
	}
	if _, ok := tracerPID("Name:\tvps2vpn\n"); ok {
		t.Fatal("missing line read as present")
	}
}
