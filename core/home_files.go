package core

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/metacubex/mihomo/constant"
)

// errOutsideHome answers a path the host sent that is not a file under the
// Core's home directory.
var errOutsideHome = errors.New("path is outside the Core home directory")

// readHomeFile reads a file the host named by path, but only one inside the
// home directory set at init (#177). The Windows Helper runs the Core as
// LocalSystem, so a plain os.ReadFile here would read any file on the machine
// for whoever can talk to the Core. The file is opened through an os.Root on
// the home directory: a `..`, an absolute symlink, or a link or junction
// inside the home that leads out of it is refused at open time, not by
// comparing strings once beforehand.
func readHomeFile(path string) ([]byte, error) {
	root, rel, err := openHomeRoot(path)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return root.ReadFile(rel)
}

// openHomeRoot opens the home directory as a root and returns path relative
// to it. path must be absolute and below the home directory itself.
func openHomeRoot(path string) (*os.Root, string, error) {
	home := constant.Path.HomeDir()
	if home == "" || !filepath.IsAbs(home) || !filepath.IsAbs(path) {
		return nil, "", errOutsideHome
	}
	rel, err := filepath.Rel(filepath.Clean(home), filepath.Clean(path))
	if err != nil || !filepath.IsLocal(rel) || rel == "." || strings.HasPrefix(rel, "..") {
		return nil, "", errOutsideHome
	}
	root, err := os.OpenRoot(home)
	if err != nil {
		return nil, "", err
	}
	return root, rel, nil
}
