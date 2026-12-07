package core

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/component/resource"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	rp "github.com/metacubex/mihomo/rules/provider"
)

var (
	errRuleSetEmpty   = &MethodError{Code: "rule_set_empty", Message: "rule set has no usable entries"}
	errRuleSetMixed   = &MethodError{Code: "rule_set_mixed", Message: "rule set mixes domains and IP ranges"}
	errRuleSetInvalid = &MethodError{Code: "rule_set_invalid", Message: "rule set is not a readable mrs file"}
)

var zstdMagic = []byte{0x28, 0xB5, 0x2F, 0xFD}

// A name, never a path: the Core may run as root. The directory and the .mrs
// beside the source match ClashProviderExt in lib/models/common.dart.
func ruleSetCachePath(name string) (string, bool) {
	if name == "" || name[0] == '.' {
		return "", false
	}
	for _, r := range name {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '.' || r == '-' || r == '_') {
			return "", false
		}
	}
	return filepath.Join(constant.Path.HomeDir(), "providers", "rules", name), true
}

func ruleSetClaimKey(source string) string {
	key := source
	if runtime.GOOS == "windows" || runtime.GOOS == "darwin" {
		key = strings.ToLower(key)
	}
	for strings.HasSuffix(key, ".mrs") {
		key = strings.TrimSuffix(key, ".mrs")
	}
	return "rule-set:" + key
}

func handleCompileRuleSet(params CompileRuleSetParams) (*RuleSetInfo, error) {
	if !isInit.Load() {
		return nil, errNotInitialized
	}
	source, ok := ruleSetCachePath(params.Name)
	if !ok {
		return nil, &MethodError{Code: "invalid_arguments", Message: "invalid rule set name"}
	}
	key := ruleSetClaimKey(source)
	if !claimUpdate(key) {
		return nil, &MethodError{Code: "rule_set_updating", Message: "rule set is already being compiled"}
	}
	defer releaseUpdate(key)
	var buf []byte
	var err error
	if params.URL != "" {
		buf, err = downloadRuleSet(params.URL, source)
	} else {
		buf, err = os.ReadFile(source)
	}
	if err != nil {
		return nil, err
	}
	info, mrs, err := compileRuleSet(buf, params.URL == "")
	if err != nil {
		return nil, err
	}
	if params.URL != "" {
		if err := writeRuleSetFile(source, buf); err != nil {
			return nil, err
		}
	}
	if mrs != nil {
		if err := writeRuleSetFile(source+".mrs", mrs); err != nil {
			return nil, err
		}
	} else if err := os.Remove(source + ".mrs"); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	return info, nil
}

// maxRuleSetBytes caps a rule-set download; a bigger body is cut short and
// then fails to parse instead of filling memory.
const maxRuleSetBytes = 64 << 20

func downloadRuleSet(url string, path string) ([]byte, error) {
	buf, _, err := resource.NewHTTPVehicle(url, path, "", nil, resource.DefaultHttpTimeout, maxRuleSetBytes).
		Read(context.Background(), utils.HashType{})
	if err != nil {
		if methodErr := requestMethodError(err, map[string]any{}); methodErr != nil {
			return nil, methodErr
		}
		return nil, err
	}
	return buf, nil
}

func writeRuleSetFile(path string, buf []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	// The directory belongs to the user while the Core may run as root, so the
	// temp file is created afresh rather than opened through whatever is there.
	file, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	temp := file.Name()
	defer os.Remove(temp)
	if err = file.Chmod(0o644); err == nil {
		_, err = file.Write(buf)
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err := renameReplacing(temp, path); err != nil {
		return err
	}
	scheduleReclaimOwnership()
	return nil
}

func isTransientRenameError(err error) bool {
	if errors.Is(err, os.ErrPermission) {
		return true
	}
	var errno syscall.Errno
	if errors.As(err, &errno) {
		// ERROR_SHARING_VIOLATION (32) and ERROR_LOCK_VIOLATION (33) on Windows.
		return errno == 32 || errno == 33
	}
	return false
}

// renameReplacing moves temp over path. On Windows a rename onto a file that
// another writer is replacing at the same moment fails with "Access is
// denied" or a sharing violation for a few milliseconds, so transient errors
// are retried briefly there.
func renameReplacing(temp, path string) error {
	err := os.Rename(temp, path)
	for i := 0; err != nil && runtime.GOOS == "windows" && isTransientRenameError(err) && i < 50; i++ {
		time.Sleep(10 * time.Millisecond)
		err = os.Rename(temp, path)
	}
	return err
}

func compileRuleSet(buf []byte, allowEmpty bool) (*RuleSetInfo, []byte, error) {
	if bytes.HasPrefix(buf, zstdMagic) {
		for _, behavior := range []cp.RuleBehavior{cp.Domain, cp.IPCIDR} {
			if rp.ConvertToMrs(buf, behavior, cp.MrsRule, io.Discard) == nil {
				return ruleSetInfo(cp.MrsRule, behavior), nil, nil
			}
		}
		return nil, nil, errRuleSetInvalid
	}
	format, entries := ruleSetEntries(buf)
	if len(entries) == 0 && allowEmpty {
		return ruleSetInfo(format, cp.Classical), nil, nil
	}
	behavior, keys, err := classifyRuleSet(entries)
	if err != nil {
		return nil, nil, err
	}
	info := ruleSetInfo(format, behavior)
	if behavior == cp.Classical {
		return info, nil, nil
	}
	var mrs bytes.Buffer
	// With an in-memory writer the only failure left is that no key parsed.
	if err := rp.ConvertToMrs(joinLinesBytes(keys), behavior, cp.TextRule, &mrs); err != nil {
		return nil, nil, errRuleSetEmpty
	}
	return info, mrs.Bytes(), nil
}

func joinLinesBytes(lines []string) []byte {
	if len(lines) == 0 {
		return nil
	}
	total := len(lines) - 1
	for _, line := range lines {
		total += len(line)
	}
	out := make([]byte, 0, total)
	for i, line := range lines {
		if i > 0 {
			out = append(out, '\n')
		}
		out = append(out, line...)
	}
	return out
}

func ruleSetInfo(format cp.RuleFormat, behavior cp.RuleBehavior) *RuleSetInfo {
	formats := map[cp.RuleFormat]string{cp.YamlRule: "yaml", cp.TextRule: "text", cp.MrsRule: "mrs"}
	return &RuleSetInfo{Behavior: strings.ToLower(behavior.String()), Format: formats[format]}
}

func mayBeYamlRuleSet(buf []byte) bool {
	return bytes.Contains(buf, []byte("payload")) ||
		bytes.Contains(buf, []byte("rules")) ||
		bytes.Contains(buf, []byte("\\u")) ||
		bytes.Contains(buf, []byte("\\x"))
}

func ruleSetEntries(buf []byte) (cp.RuleFormat, []string) {
	if mayBeYamlRuleSet(buf) {
		var schema struct {
			Payload *[]string `yaml:"payload"`
			Rules   *[]string `yaml:"rules"`
		}
		if yaml.Unmarshal(buf, &schema) == nil && (schema.Payload != nil || schema.Rules != nil) {
			total := 0
			if schema.Payload != nil {
				total += len(*schema.Payload)
			}
			if schema.Rules != nil {
				total += len(*schema.Rules)
			}
			entries := make([]string, 0, total)
			for _, list := range []*[]string{schema.Payload, schema.Rules} {
				if list == nil {
					continue
				}
				for _, entry := range *list {
					if entry = strings.TrimSpace(entry); entry != "" {
						entries = append(entries, entry)
					}
				}
			}
			return cp.YamlRule, entries
		}
	}
	text := string(buf)
	entries := make([]string, 0, bytes.Count(buf, []byte{'\n'})+1)
	for len(text) > 0 {
		var line string
		if nl := strings.IndexByte(text, '\n'); nl >= 0 {
			line = text[:nl]
			text = text[nl+1:]
		} else {
			line = text
			text = ""
		}
		line = strings.TrimSpace(line)
		if line == "" || line[0] == '#' || strings.HasPrefix(line, "//") {
			continue
		}
		entries = append(entries, line)
	}
	return cp.TextRule, entries
}

func classifyRuleSet(entries []string) (cp.RuleBehavior, []string, error) {
	if len(entries) == 0 {
		return cp.Classical, nil, errRuleSetEmpty
	}
	for _, entry := range entries {
		if strings.IndexByte(entry, ',') >= 0 {
			behavior, keys := classifyClassical(entries)
			return behavior, keys, nil
		}
	}
	var cidrs []string
	seenDomain := false
	for _, entry := range entries {
		if cidr, ok := parseCIDR(entry); ok {
			if seenDomain {
				return cp.Classical, nil, errRuleSetMixed
			}
			if cidrs == nil {
				cidrs = make([]string, 0, len(entries))
			}
			cidrs = append(cidrs, cidr)
		} else {
			if len(cidrs) > 0 {
				return cp.Classical, nil, errRuleSetMixed
			}
			seenDomain = true
		}
	}
	if len(cidrs) == 0 {
		return cp.Domain, entries, nil
	}
	return cp.IPCIDR, cidrs, nil
}

func classifyClassical(entries []string) (cp.RuleBehavior, []string) {
	var domains []string
	var cidrs []string
	for _, entry := range entries {
		ruleType, value, ok := strings.Cut(entry, ",")
		if !ok || strings.IndexByte(value, ',') >= 0 {
			return cp.Classical, nil
		}
		value = strings.TrimSpace(value)
		switch strings.ToUpper(strings.TrimSpace(ruleType)) {
		case "DOMAIN":
			if len(cidrs) > 0 || !plainDomain(value) {
				return cp.Classical, nil
			}
			if domains == nil {
				domains = make([]string, 0, len(entries))
			}
			domains = append(domains, value)
		case "DOMAIN-SUFFIX":
			if len(cidrs) > 0 || !plainDomain(value) {
				return cp.Classical, nil
			}
			if domains == nil {
				domains = make([]string, 0, len(entries))
			}
			domains = append(domains, "+."+value)
		case "IP-CIDR", "IP-CIDR6":
			if len(domains) > 0 {
				return cp.Classical, nil
			}
			if _, err := netip.ParsePrefix(value); err != nil {
				return cp.Classical, nil
			}
			if cidrs == nil {
				cidrs = make([]string, 0, len(entries))
			}
			cidrs = append(cidrs, value)
		default:
			return cp.Classical, nil
		}
	}
	if len(cidrs) == 0 {
		return cp.Domain, domains
	}
	return cp.IPCIDR, cidrs
}

// A domain set reads a leading dot, "+" and "*" as wildcards.
func plainDomain(value string) bool {
	return value != "" && value[0] != '.' && !strings.ContainsAny(value, "+*/")
}

func parseCIDR(entry string) (string, bool) {
	if entry == "" {
		return "", false
	}
	hasColon := strings.IndexByte(entry, ':') >= 0
	if !hasColon && (entry[0] < '0' || entry[0] > '9') {
		return "", false
	}
	if strings.IndexByte(entry, '/') >= 0 {
		if _, err := netip.ParsePrefix(entry); err == nil {
			return entry, true
		}
		return "", false
	}
	if addr, err := netip.ParseAddr(entry); err == nil {
		addr = addr.WithZone("")
		return netip.PrefixFrom(addr, addr.BitLen()).String(), true
	}
	return "", false
}
