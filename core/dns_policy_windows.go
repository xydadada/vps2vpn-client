//go:build windows

package core

import (
	"errors"
	"net/netip"
	"sync"

	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/log"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// While our TUN is up, a local Name Resolution Policy Table rule sends every name (namespace ".") to the
// TUN's DNS address. Without it, Windows with a second TUN up (another VPN) asks that adapter's DNS first;
// strict-route blocks it and every lookup waits 10-30 s for the timeout before trying ours (#307, #84).
// The rule is local (Dnscache\Parameters, not Group Policy) and the DNS client picks it up at once.
// It must never outlive the TUN: the core removes it when the TUN goes down or the core shuts down,
// and the Helper removes it at service start and whenever the core it launched exits (crash included).
const (
	dnsPolicyBase = `SYSTEM\CurrentControlSet\Services\Dnscache\Parameters\DnsPolicyConfig`
	// DnsPolicyKeyName is shared with services/helper (service/windows.rs); keep both in step.
	dnsPolicyKeyName      = `{5E1B0D8A-6C2F-4B57-9C1E-7A0B5F2D3C41}`
	dnsPolicyOverrideDNS  = 0x8 // ConfigOptions: GenericDNSServers applies
	dnsPolicyRuleVersion  = 2
	dnsPolicyRuleComment  = "vps2vpn: DNS goes to the vps2vpn TUN while it is connected"
	dnsPolicyNamespaceAll = "."
)

var (
	dnsPolicyMu      sync.Mutex
	dnsPolicyServers string // what the rule on disk says, "" when we removed it
	flushDNSCache    = windows.NewLazySystemDLL("dnsapi.dll").NewProc("DnsFlushResolverCache")
)

// tunDNSServers is the address mihomo gives the TUN adapter as its DNS server (sing_tun: first address
// of each inet4/inet6 prefix, plus one), or "" when the TUN is not up with automatic routes.
func tunDNSServers() string {
	tun := listener.GetTunConf()
	if !isRunning.Load() || !tun.Enable || !tun.AutoRoute {
		return ""
	}
	var servers []netip.Addr
	for _, prefix := range tun.Inet4Address {
		servers = append(servers, prefix.Addr().Next())
	}
	if len(servers) == 0 {
		return ""
	}
	out := ""
	for i, a := range servers {
		if i > 0 {
			out += ";"
		}
		out += a.String()
	}
	return out
}

// syncDNSPolicy writes or removes the rule so it matches the TUN. Safe to call often.
func syncDNSPolicy() {
	setDNSPolicy(tunDNSServers())
}

func removeDNSPolicy() {
	setDNSPolicy("")
}

func setDNSPolicy(servers string) {
	dnsPolicyMu.Lock()
	defer dnsPolicyMu.Unlock()
	if servers == dnsPolicyServers && servers != "" {
		return
	}
	var err error
	if servers == "" {
		err = deleteDNSPolicyKey()
	} else {
		err = writeDNSPolicyKey(servers)
	}
	if err != nil {
		log.Warnln("[DNS policy] %s rule: %v", map[bool]string{true: "remove", false: "write"}[servers == ""], err)
		if servers != "" {
			_ = deleteDNSPolicyKey() // never leave half a rule behind
			servers = ""
		}
	}
	dnsPolicyServers = servers
	_, _, _ = flushDNSCache.Call()
}

func writeDNSPolicyKey(servers string) error {
	key, _, err := registry.CreateKey(registry.LOCAL_MACHINE, dnsPolicyBase+`\`+dnsPolicyKeyName, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer key.Close()
	for _, set := range []func() error{
		func() error { return key.SetDWordValue("Version", dnsPolicyRuleVersion) },
		func() error { return key.SetStringsValue("Name", []string{dnsPolicyNamespaceAll}) },
		func() error { return key.SetStringValue("GenericDNSServers", servers) },
		func() error { return key.SetStringValue("IPSECCARestriction", "") },
		func() error { return key.SetStringValue("Comment", dnsPolicyRuleComment) },
		func() error { return key.SetStringValue("DisplayName", "vps2vpn") },
		// ConfigOptions last: until it is set the rule overrides nothing
		func() error { return key.SetDWordValue("ConfigOptions", dnsPolicyOverrideDNS) },
	} {
		if err := set(); err != nil {
			return err
		}
	}
	return nil
}

func deleteDNSPolicyKey() error {
	err := registry.DeleteKey(registry.LOCAL_MACHINE, dnsPolicyBase+`\`+dnsPolicyKeyName)
	if err == nil || errors.Is(err, registry.ErrNotExist) || errors.Is(err, windows.ERROR_FILE_NOT_FOUND) {
		return nil
	}
	return err
}
