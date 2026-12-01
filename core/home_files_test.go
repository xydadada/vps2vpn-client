package core

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"

	"github.com/metacubex/mihomo/constant"
)

var testHomes sync.Map // *testing.T -> string

// testHome makes a fresh directory the Core home for the rest of t and
// returns it; later calls in the same test return the same directory. Files a
// test hands the Core by path have to be in it (#177).
func testHome(t *testing.T) string {
	t.Helper()
	if home, ok := testHomes.Load(t); ok {
		return home.(string)
	}
	home := t.TempDir()
	previous := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	testHomes.Store(t, home)
	t.Cleanup(func() {
		constant.SetHomeDir(previous)
		testHomes.Delete(t)
	})
	return home
}

func TestReadHomeFileReadsAFileInTheHome(t *testing.T) {
	home := testHome(t)
	path := filepath.Join(home, "profiles", "1.yaml")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("mode: rule\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	got, err := readHomeFile(path)
	if err != nil || string(got) != "mode: rule\n" {
		t.Fatalf("readHomeFile = %q, %v", got, err)
	}
}

func TestReadHomeFileRefusesPathsOutsideTheHome(t *testing.T) {
	home := testHome(t)
	outside := filepath.Join(t.TempDir(), "secret.yaml")
	if err := os.WriteFile(outside, []byte("secret"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{
		outside,
		filepath.Join(home, "..", filepath.Base(filepath.Dir(outside)), "secret.yaml"),
		filepath.Join(home, "profiles", "..", "..", "secret.yaml"),
		home,
		"profiles/1.yaml",
		"",
	} {
		if got, err := readHomeFile(path); !errors.Is(err, errOutsideHome) {
			t.Errorf("readHomeFile(%q) = %q, %v; want errOutsideHome", path, got, err)
		}
	}
}

func TestReadHomeFileRefusesALinkThatLeadsOutOfTheHome(t *testing.T) {
	home := testHome(t)
	outsideDir := t.TempDir()
	outside := filepath.Join(outsideDir, "secret.yaml")
	if err := os.WriteFile(outside, []byte("secret"), 0o600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(home, "link.yaml")
	if err := os.Symlink(outside, link); err != nil {
		if runtime.GOOS == "windows" {
			t.Skip("creating symlinks needs a privilege this runner lacks")
		}
		t.Fatal(err)
	}
	if got, err := readHomeFile(link); err == nil {
		t.Errorf("readHomeFile through a file link out of the home = %q", got)
	}
	dirLink := filepath.Join(home, "profiles")
	if err := os.Symlink(outsideDir, dirLink); err != nil {
		t.Fatal(err)
	}
	if got, err := readHomeFile(filepath.Join(dirLink, "secret.yaml")); err == nil {
		t.Errorf("readHomeFile through a directory link out of the home = %q", got)
	}
}

func TestReadHomeFileRefusesEverythingWithoutAHome(t *testing.T) {
	previous := constant.Path.HomeDir()
	constant.SetHomeDir("relative-home")
	t.Cleanup(func() { constant.SetHomeDir(previous) })
	if _, err := readHomeFile(filepath.Join(t.TempDir(), "x.yaml")); !errors.Is(err, errOutsideHome) {
		t.Fatalf("readHomeFile with a relative home = %v, want errOutsideHome", err)
	}
}

func TestPathMethodsRefuseFilesOutsideTheHome(t *testing.T) {
	testHome(t)
	outside := filepath.Join(t.TempDir(), "config.yaml")
	if err := os.WriteFile(outside, []byte("mode: rule\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	params := PathParams{Path: outside}
	if issue := handleValidateConfig(params); issue == nil {
		t.Error("handleValidateConfig read a file outside the home")
	}
	if _, err := handleReadConfig(params); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleReadConfig = %v", err)
	}
	if _, err := handleGetProfileBase(params); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleGetProfileBase = %v", err)
	}
	if _, err := handleGetProfileOutbounds(params); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleGetProfileOutbounds = %v", err)
	}
	if _, err := handleConvertProxies(params); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleConvertProxies = %v", err)
	}
	if _, err := handleDumpRuleSet(params); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleDumpRuleSet = %v", err)
	}
	if _, err := handleDecryptConfig(DecryptConfigParams{Path: outside}); !errors.Is(err, errOutsideHome) {
		t.Errorf("handleDecryptConfig = %v", err)
	}
	if _, err := mergeProfileBase(&SetupBase{Path: outside, Overlay: "{}"}); !errors.Is(err, errOutsideHome) {
		t.Errorf("mergeProfileBase = %v", err)
	}
}
