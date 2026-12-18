package core

import (
	"fmt"
	"net/netip"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"unicode/utf8"

	"github.com/metacubex/mihomo/config"
)

const (
	vpsSmartGroup = "⚡ 智能线路"
	vpsCheapGroup = "⚡ 低倍率线路"
	vpsDearGroup  = "⚡ 高倍率线路"
	vpsFirstGroup = "⚡ 首选线路"
	vpsBusyGroup  = "⚡ 拥挤线路"
	vpsDownGroup  = "⚡ 维护中线路"
	vpsAIGroup    = "🤖 AI 专线"
	vpsProbeURL   = "https://www.gstatic.com/generate_204"
	// The AI group's check asks Anthropic's API itself. Without a key it
	// answers 401 where Claude is offered and 403 where it is refused, so a
	// line whose exit the AI sites turn away is found by asking, not guessed
	// from its name. Any other answer, an outage's 5xx included, counts as
	// reachable: only a refusal or no answer moves the group on.
	vpsAIProbeURL    = "https://api.anthropic.com/v1/models"
	vpsAIProbeStatus = "200-402/404-599"
)

// Set from CoreOptions.SmartLines before each config load.
var vpsSmartEnabled atomic.Bool

// Set from CoreOptions.SmartHighRate; off, lines above 1x only stand by.
var vpsSmartHighRate atomic.Bool

// Our panel's maintenance and crowded lines, by exact name.
var vpsLineStatus atomic.Pointer[vpsLineStates]

type vpsLineStates struct{ down, busy map[string]bool }

func vpsStoreLineStatus(down, busy []string) *vpsLineStates {
	states := &vpsLineStates{down: map[string]bool{}, busy: map[string]bool{}}
	for _, name := range down {
		states.down[name] = true
	}
	for _, name := range busy {
		states.busy[name] = true
	}
	return vpsLineStatus.Swap(states)
}

const (
	vpsTierFirst = iota
	vpsTierBusy
	vpsTierDear
	vpsTierDown
)

// A rate ending a name: "×5", "· 5.0x", "[2x]", "倍率:1.5", "x0.5", "2倍".
var vpsRateTail = regexp.MustCompile(`(?i)(?:^|[\s·|_,，\-\[(（【])[\[(（【]?\s*(?:[x×]\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*(?:[x×]|倍率?)|倍率\s*[:：]?\s*(\d+(?:\.\d+)?))\s*[\])）】]?\s*$`)

var vpsRateAnywhere = regexp.MustCompile(`(?i)[\[(（【]\s*(?:[x×]\s*(\d+(?:\.\d+)?)|(\d+(?:\.\d+)?)\s*(?:[x×]|倍率?)|倍率\s*[:：]?\s*(\d+(?:\.\d+)?))\s*[\])）】]|倍率\s*[:：]?\s*(\d+(?:\.\d+)?)`)

func vpsLineRate(name string) float64 {
	return vpsLineRateWithStem(name, vpsLineStem(name))
}

func hasRateMarker(s string) bool {
	return strings.IndexByte(s, 'x') >= 0 ||
		strings.IndexByte(s, 'X') >= 0 ||
		strings.Contains(s, "×") ||
		strings.Contains(s, "倍")
}

func vpsLineRateWithStem(name, stem string) float64 {
	if !hasRateMarker(name) {
		return 1
	}
	m := vpsRateTail.FindStringSubmatch(stem)
	if m == nil {
		m = vpsRateAnywhere.FindStringSubmatch(name)
	}
	if m == nil {
		return 1
	}
	for _, s := range m[1:] {
		if r, err := strconv.ParseFloat(s, 64); err == nil && r > 0 {
			return r
		}
	}
	return 1
}

var vpsAIDomains = []string{
	"anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com", "clau.de",
	"openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com", "sora.com",
	"gemini.google.com", "notebooklm.google.com", "generativelanguage.googleapis.com", "aistudio.google.com",
	"alkalimakersuite-pa.clients6.google.com", "proactivebackend-pa.googleapis.com", "ai.google.dev",
	"deepmind.google", "perplexity.ai", "x.ai", "grok.com", "chatgptusercontent.com", "character.ai",
	"replicate.com", "suno.com", "runwayml.com", "gemini.google", "bard.google.com", "makersuite.google.com",
	"aisandbox-pa.googleapis.com",
}

var vpsNonAISets = map[string]bool{
	"cn":                      true,
	"private":                 true,
	"lan":                     true,
	"direct":                  true,
	"reject":                  true,
	"apple":                   true,
	"apple-cn":                true,
	"microsoft":               true,
	"microsoft-cn":            true,
	"steam-cn":                true,
	"cn-download":             true,
	"cn-ip":                   true,
	"private-ip":              true,
	"telegram":                true,
	"telegram-ip":             true,
	"ads":                     true,
	"category-ads-all":        true,
	"category-public-tracker": true,
	"category-pt":             true,
	"cncidr":                  true,
	"lancidr":                 true,
	"gfw":                     true,
	"tld-not-cn":              true,
	"geolocation-!cn":         true,
	"proxy":                   true,
	"google-cn":               true,
	"youtube":                 true,
	"netflix":                 true,
	"disney":                  true,
	"hbo":                     true,
	"primevideo":              true,
	"spotify":                 true,
	"tiktok":                  true,
	"bilibili":                true,
	"bahamut":                 true,
	"twitter":                 true,
	"facebook":                true,
	"instagram":               true,
	"github":                  true,
	"steam":                   true,
	"speedtest":               true,
	"paypal":                  true,
	"onedrive":                true,
	"icloud":                  true,
}

type vpsEnhanceResult struct {
	fingerprinted []int
	selectIndex   int
	addedGroups   int
	addedRules    int
}

// vpsIsReality reports a VLESS line with Reality, which wants a TLS fingerprint.
func vpsIsReality(p map[string]any) bool {
	rawType, _ := p["type"].(string)
	if strings.ToLower(strings.TrimSpace(rawType)) != "vless" {
		return false
	}
	opts, ok := p["reality-opts"].(map[string]any)
	return ok && opts != nil
}

// vpsIsUDPLine reports a QUIC line (Hysteria, TUIC), the ones UDP throttling hurts.
func vpsIsUDPLine(p map[string]any) bool {
	rawType, _ := p["type"].(string)
	switch strings.ToLower(strings.TrimSpace(rawType)) {
	case "hysteria2", "hysteria", "tuic":
		return true
	}
	return false
}

// vpsLineRank: lower is tried first; -1 means not a line to the outside.
// tcpFirst puts Reality ahead of the QUIC lines, as the panel's tcp_first does.
func vpsLineRank(p map[string]any, tcpFirst bool) int {
	rawType, ok := p["type"].(string)
	if !ok {
		return -1
	}
	t := strings.ToLower(strings.TrimSpace(rawType))
	if t == "" {
		return -1
	}
	switch t {
	case "hysteria2", "hysteria", "tuic":
		if tcpFirst {
			return 1
		}
		return 0
	case "vless":
		if vpsIsReality(p) {
			if tcpFirst {
				return 0
			}
			return 1
		}
		return 2
	case "trojan", "anytls", "vmess", "wireguard":
		return 2
	case "ss", "ssr", "snell", "socks5", "http", "ssh":
		return 3
	case "direct", "reject", "reject-drop", "pass", "dns", "compatible":
		return -1
	}
	return 3
}

// vpsSubscriptionTCPFirst reads the order the subscription itself chose: the
// first fallback group that holds a Reality and a QUIC line of one server
// decides, by which of the two it lists first. A vps2vpn panel with tcp_first
// on lists Reality first; without such a group the QUIC lines lead.
func vpsSubscriptionTCPFirst(raw *config.RawConfig) bool {
	byName := make(map[string]map[string]any, len(raw.Proxy))
	for _, p := range raw.Proxy {
		if name := vpsName(p); name != "" {
			byName[name] = p
		}
	}
	for _, g := range raw.ProxyGroup {
		if strings.ToLower(strings.TrimSpace(fmt.Sprint(g["type"]))) != "fallback" {
			continue
		}
		var names []string
		switch values := g["proxies"].(type) {
		case []any:
			for _, v := range values {
				if name, ok := v.(string); ok {
					names = append(names, name)
				}
			}
		case []string:
			names = values
		}
		reality := map[string]bool{}
		udp := map[string]bool{}
		for _, name := range names {
			p, ok := byName[name]
			if !ok {
				continue
			}
			server := vpsProxyServer(p)
			if server == "" {
				continue
			}
			switch {
			case vpsIsReality(p):
				if udp[server] {
					return false
				}
				reality[server] = true
			case vpsIsUDPLine(p):
				if reality[server] {
					return true
				}
				udp[server] = true
			}
		}
	}
	return false
}

func vpsName(p map[string]any) string {
	name, _ := p["name"].(string)
	return name
}

func vpsProxyServer(p map[string]any) string {
	server, _ := p["server"].(string)
	server = strings.TrimSpace(server)
	if server == "" {
		switch peers := p["peers"].(type) {
		case []any:
			if len(peers) > 0 {
				if peer, ok := peers[0].(map[string]any); ok {
					server, _ = peer["server"].(string)
					server = strings.TrimSpace(server)
				}
			}
		case []map[string]any:
			if len(peers) > 0 {
				server, _ = peers[0]["server"].(string)
				server = strings.TrimSpace(server)
			}
		}
	}
	server = strings.ToLower(strings.TrimSpace(server))
	if strings.HasPrefix(server, "[") && strings.HasSuffix(server, "]") {
		server = strings.TrimSpace(server[1 : len(server)-1])
	}
	if server == "" {
		return ""
	}
	if addr, err := netip.ParseAddr(server); err == nil {
		return addr.Unmap().String()
	}
	return strings.TrimRight(server, ".")
}

func vpsNameTaken(raw *config.RawConfig, name string) bool {
	switch name {
	case "DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS", "PASS-RULE", "GLOBAL":
		return true
	}
	if _, exists := raw.ProxyProvider[name]; exists {
		return true
	}
	for _, p := range raw.Proxy {
		if vpsName(p) == name {
			return true
		}
	}
	for _, g := range raw.ProxyGroup {
		if vpsName(g) == name {
			return true
		}
	}
	return false
}

func asciiLower(s string) string {
	for i := 0; i < len(s); i++ {
		if s[i] >= 'A' && s[i] <= 'Z' {
			return strings.ToLower(s)
		}
	}
	return s
}

func hasDomainSuffix(host, suffix string) bool {
	return len(host) > len(suffix) &&
		host[len(host)-len(suffix)-1] == '.' &&
		strings.HasSuffix(host, suffix)
}

func vpsDomainMatchesAINorm(payload string, isSuffix bool) bool {
	payload = strings.TrimSuffix(payload, ".")
	if payload == "" {
		return false
	}
	for _, domain := range vpsAIDomains {
		if payload == domain || hasDomainSuffix(payload, domain) ||
			isSuffix && hasDomainSuffix(domain, payload) && !vpsSharedAIParent(payload) {
			return true
		}
	}
	return false
}

// A rule for a parent AI sites share with a whole company or TLD picks no route for AI.
var vpsSharedAIParents = []string{"google.com", "googleapis.com", "clients6.google.com", "google.dev", "google"}

func vpsSharedAIParent(payload string) bool {
	return !strings.Contains(payload, ".") || slices.Contains(vpsSharedAIParents, payload)
}

func vpsKeywordPicksAI(keyword string) bool {
	for _, parent := range vpsSharedAIParents {
		if strings.Contains(parent, keyword) {
			return false
		}
	}
	for _, domain := range vpsAIDomains {
		if strings.Contains(domain, keyword) {
			return true
		}
	}
	return false
}

func vpsDomainMatchesAI(payload string, isSuffix bool) bool {
	return vpsDomainMatchesAINorm(asciiLower(strings.TrimSpace(payload)), isSuffix)
}

func vpsWildcardMatches(pattern, text string) bool {
	if strings.HasPrefix(pattern, "+.") {
		rest := pattern[2:]
		if vpsWildcardMatches(rest, text) {
			return true
		}
		for i := 0; i < len(text); i++ {
			if text[i] == '.' && vpsWildcardMatches(rest, text[i+1:]) {
				return true
			}
		}
		return false
	}
	n, m := len(pattern), len(text)
	dp := make([]bool, m+1)
	next := make([]bool, m+1)
	dp[0] = true
	for i := 0; i < n; i++ {
		clear(next)
		ch := pattern[i]
		switch ch {
		case '*':
			for j := 0; j <= m; j++ {
				if dp[j] {
					next[j] = true
				} else if j > 0 && next[j-1] && text[j-1] != '.' {
					next[j] = true
				}
			}
		case '+':
			for j := 1; j <= m; j++ {
				if dp[j-1] || next[j-1] {
					next[j] = true
				}
			}
		case '?':
			for j := 1; j <= m; j++ {
				if dp[j-1] && text[j-1] != '.' {
					next[j] = true
				}
			}
		default:
			for j := 1; j <= m; j++ {
				if dp[j-1] && text[j-1] == ch {
					next[j] = true
				}
			}
		}
		dp, next = next, dp
	}
	return dp[m]
}

func vpsWildcardMatchesAI(pattern string) bool {
	pattern = strings.TrimSuffix(asciiLower(strings.TrimSpace(pattern)), ".")
	if pattern == "" {
		return false
	}
	last := strings.LastIndexAny(pattern, "*+?")
	if last < 0 {
		return vpsDomainMatchesAINorm(pattern, false)
	}
	if last == 0 && strings.HasPrefix(pattern, "*.") && vpsDomainMatchesAINorm(pattern[2:], false) {
		return true
	}
	tail := pattern[last+1:]
	for _, domain := range vpsAIDomains {
		// A longer literal tail matching the subdomain probe already ends in "." + domain.
		if hasDomainSuffix(pattern, domain) ||
			strings.HasSuffix(domain, tail) && (vpsWildcardMatches(pattern, domain) || vpsWildcardMatches(pattern, "a."+domain)) {
			return true
		}
	}
	return false
}

func vpsRuleProvider(providers map[string]map[string]any, name string) (map[string]any, bool) {
	if len(providers) == 0 {
		return nil, false
	}
	if p, ok := providers[name]; ok {
		return p, true
	}
	for key, p := range providers {
		if strings.EqualFold(key, name) {
			return p, true
		}
	}
	return nil, false
}

func vpsInlineProviderRoutesAI(provider map[string]any) bool {
	behavior := asciiLower(strings.TrimSpace(fmt.Sprint(provider["behavior"])))
	if behavior == "ipcidr" {
		return false
	}
	var entries []string
	switch raw := provider["payload"].(type) {
	case []any:
		entries = make([]string, 0, len(raw))
		for _, item := range raw {
			if s, ok := item.(string); ok {
				entries = append(entries, s)
			}
		}
	case []string:
		entries = raw
	default:
		return false
	}
	if behavior == "domain" {
		for _, entry := range entries {
			entry = strings.TrimSuffix(asciiLower(strings.TrimSpace(entry)), ".")
			if entry == "" {
				continue
			}
			if strings.HasPrefix(entry, "+.") || strings.HasPrefix(entry, ".") {
				suffix := strings.TrimPrefix(strings.TrimPrefix(entry, "+."), ".")
				if vpsDomainMatchesAINorm(suffix, true) {
					return true
				}
				continue
			}
			if strings.ContainsAny(entry, "*+?") {
				if vpsWildcardMatchesAI(entry) {
					return true
				}
				continue
			}
			if vpsDomainMatchesAINorm(entry, false) {
				return true
			}
		}
		return false
	}
	return vpsRoutesAIWithProviders(entries, nil)
}

func vpsRoutesAI(rules []string) bool {
	return vpsRoutesAIWithProviders(rules, nil)
}

func splitRulePrefix(rule string) (kind, payload string, ok bool) {
	c1 := strings.IndexByte(rule, ',')
	if c1 < 0 {
		return "", "", false
	}
	rest := rule[c1+1:]
	if c2 := strings.IndexByte(rest, ','); c2 >= 0 {
		rest = rest[:c2]
	}
	return strings.TrimSpace(rule[:c1]), strings.TrimSpace(rest), true
}

func vpsRoutesAIWithProviders(rules []string, ruleProviders map[string]map[string]any) bool {
	for _, rule := range rules {
		kind, rawPayload, ok := splitRulePrefix(rule)
		if !ok {
			continue
		}
		switch {
		case strings.EqualFold(kind, "DOMAIN-SUFFIX"):
			if vpsDomainMatchesAINorm(asciiLower(rawPayload), true) {
				return true
			}
		case strings.EqualFold(kind, "DOMAIN"):
			if vpsDomainMatchesAINorm(asciiLower(rawPayload), false) {
				return true
			}
		case strings.EqualFold(kind, "RULE-SET"):
			if provider, ok := vpsRuleProvider(ruleProviders, rawPayload); ok &&
				strings.EqualFold(strings.TrimSpace(fmt.Sprint(provider["type"])), "inline") {
				if vpsInlineProviderRoutesAI(provider) {
					return true
				}
				continue
			}
			if !vpsNonAISets[asciiLower(rawPayload)] {
				return true
			}
		case strings.EqualFold(kind, "GEOSITE"):
			if !vpsNonAISets[asciiLower(rawPayload)] {
				return true
			}
		case strings.EqualFold(kind, "SUB-RULE"),
			strings.EqualFold(kind, "DOMAIN-REGEX"),
			strings.EqualFold(kind, "AND"),
			strings.EqualFold(kind, "OR"),
			strings.EqualFold(kind, "NOT"):
			return true
		case strings.EqualFold(kind, "DOMAIN-WILDCARD"):
			if vpsWildcardMatchesAI(rawPayload) {
				return true
			}
		case strings.EqualFold(kind, "DOMAIN-KEYWORD"):
			if payload := asciiLower(rawPayload); len(payload) >= 3 && vpsKeywordPicksAI(payload) {
				return true
			}
		}
	}
	return false
}

// vps2vpnEnhance adds the smart groups to raw in place. The AI rules go
// after the first userRules rules (the user's own); a negative userRules
// leaves the rules alone.
func vps2vpnEnhance(raw *config.RawConfig, userRules int) {
	_ = vps2vpnEnhanceResult(raw, userRules)
}

func vpsTakenSet(raw *config.RawConfig) map[string]bool {
	taken := make(map[string]bool, 7+len(raw.ProxyProvider)+len(raw.Proxy)+len(raw.ProxyGroup))
	taken["DIRECT"] = true
	taken["REJECT"] = true
	taken["REJECT-DROP"] = true
	taken["COMPATIBLE"] = true
	taken["PASS"] = true
	taken["PASS-RULE"] = true
	taken["GLOBAL"] = true
	for name := range raw.ProxyProvider {
		taken[name] = true
	}
	for _, p := range raw.Proxy {
		if name := vpsName(p); name != "" {
			taken[name] = true
		}
	}
	for _, g := range raw.ProxyGroup {
		if name := vpsName(g); name != "" {
			taken[name] = true
		}
	}
	return taken
}

func vps2vpnEnhanceResult(raw *config.RawConfig, userRules int) vpsEnhanceResult {
	result := vpsEnhanceResult{selectIndex: -1}
	if !vpsSmartEnabled.Load() {
		return result
	}
	type line struct {
		name   string
		stem   string
		addr   string
		server int
		rank   int
		tier   int
	}
	lines := make([]line, 0, len(raw.Proxy))
	servers := make(map[string]int, len(raw.Proxy))
	tcpFirst := vpsSubscriptionTCPFirst(raw)
	for i, p := range raw.Proxy {
		rank := vpsLineRank(p, tcpFirst)
		name := vpsName(p)
		if rank < 0 || name == "" || vpsMainlandLine(name) || vpsInfoLine(name) {
			continue
		}
		if vpsIsReality(p) {
			if fp, _ := p["client-fingerprint"].(string); fp == "" {
				p["client-fingerprint"] = "chrome"
				result.fingerprinted = append(result.fingerprinted, i)
			}
		}
		server := vpsProxyServer(p)
		if server == "" {
			server = "\x00" + name
		}
		// One entry address can forward to several exits (a relay port next
		// to the machine's own lines): names that differ once the protocol
		// is off are different servers.
		stem := vpsLineStem(name)
		key := server
		if stem != name {
			key = server + "\x00" + stem
		}
		order, exists := servers[key]
		if !exists {
			order = len(servers)
			servers[key] = order
		}
		lines = append(lines, line{name: name, stem: stem, addr: server, server: order, rank: rank})
	}
	// One line has nothing to fall back to; a second protocol is what makes this useful.
	if len(lines) < 2 {
		return result
	}
	main, members, preserve := vpsMainRoute(raw.ProxyGroup, raw.Rule)
	if preserve {
		return result
	}
	taken := vpsTakenSet(raw)
	if taken[vpsSmartGroup] {
		return result
	}
	// A server's IPv6 lines have their own address; the same name with the
	// protocol taken off puts them with the server's other lines.
	type stemGroup struct {
		server int
		addrs  []string
	}
	merged := make(map[string]*stemGroup, len(servers))
	for i := range lines {
		stem := lines[i].stem
		if stem == lines[i].name {
			continue
		}
		g, ok := merged[stem]
		if !ok {
			merged[stem] = &stemGroup{server: lines[i].server, addrs: []string{lines[i].addr}}
			continue
		}
		if !slices.ContainsFunc(g.addrs, func(a string) bool { return !vpsMayShareServer(a, lines[i].addr) }) {
			lines[i].server = g.server
			g.addrs = append(g.addrs, lines[i].addr)
		}
	}
	serverRate := make(map[int]float64, len(servers))
	for _, l := range lines {
		serverRate[l.server] = max(serverRate[l.server], vpsLineRateWithStem(l.name, l.stem))
	}
	cheap, dear := 0, 0
	for _, rate := range serverRate {
		if rate > 1 {
			dear++
		} else {
			cheap++
		}
	}
	tiered := !vpsSmartHighRate.Load() && cheap > 0 && dear > 0
	status := vpsLineStatus.Load()
	serverTier := make(map[int]int, len(servers))
	for _, l := range lines {
		tier := vpsTierFirst
		switch {
		case status != nil && status.down[l.name]:
			tier = vpsTierDown
		case tiered && serverRate[l.server] > 1:
			tier = vpsTierDear
		case status != nil && status.busy[l.name]:
			tier = vpsTierBusy
		}
		serverTier[l.server] = max(serverTier[l.server], tier)
	}
	for i := range lines {
		lines[i].tier = serverTier[lines[i].server]
	}
	tierUsed := map[int]bool{}
	for _, tier := range serverTier {
		tierUsed[tier] = true
	}
	sort.SliceStable(lines, func(i, j int) bool {
		if lines[i].tier != lines[j].tier {
			return lines[i].tier < lines[j].tier
		}
		if lines[i].server != lines[j].server {
			return lines[i].server < lines[j].server
		}
		return lines[i].rank < lines[j].rank
	})
	smart := make([]string, len(lines))
	perServer := make([][]string, 0, len(serverTier))
	perServerStem := make([]string, 0, len(serverTier))
	perServerTier := make([]int, 0, len(serverTier))
	for i, l := range lines {
		smart[i] = l.name
		if i == 0 || l.server != lines[i-1].server {
			perServer = append(perServer, nil)
			perServerStem = append(perServerStem, l.stem)
			perServerTier = append(perServerTier, l.tier)
		}
		perServer[len(perServer)-1] = append(perServer[len(perServer)-1], l.name)
	}
	if len(perServer) == 1 {
		// One server: the exit IP never changes whichever line is used, so
		// the fastest of its lines (protocols, IPv4 and IPv6) is used.
		raw.ProxyGroup = append(raw.ProxyGroup, vpsInServerGroup(vpsSmartGroup, smart, false))
	} else if len(tierUsed) > 1 {
		members := map[int][]string{}
		for i, names := range perServer {
			members[perServerTier[i]] = append(members[perServerTier[i]], vpsServerGroupWithTaken(raw, taken, names, perServerStem[i]))
		}
		first := vpsFirstGroup
		if tiered {
			first = vpsCheapGroup
		}
		names := map[int]string{vpsTierFirst: first, vpsTierBusy: vpsBusyGroup, vpsTierDear: vpsDearGroup, vpsTierDown: vpsDownGroup}
		var tiers []string
		for tier := vpsTierFirst; tier <= vpsTierDown; tier++ {
			if len(members[tier]) > 0 {
				tiers = append(tiers, vpsServersInOrderWithTaken(raw, taken, names[tier], members[tier]))
			}
		}
		raw.ProxyGroup = append(raw.ProxyGroup, vpsServerFailover(vpsSmartGroup, tiers))
	} else {
		// Between servers only failover: another server is another exit IP (R-13).
		members := make([]string, 0, len(perServer))
		for i, names := range perServer {
			members = append(members, vpsServerGroupWithTaken(raw, taken, names, perServerStem[i]))
		}
		raw.ProxyGroup = append(raw.ProxyGroup, vpsServerFailover(vpsSmartGroup, members))
	}
	taken[vpsSmartGroup] = true
	result.addedGroups++
	// Offer it first in the main selector.
	if main >= 0 {
		raw.ProxyGroup[main]["proxies"] = append([]any{vpsSmartGroup}, members...)
		result.selectIndex = main
	}

	if userRules < 0 {
		return result
	}
	subStart := min(userRules, len(raw.Rule))
	if vpsRoutesAIWithProviders(raw.Rule[subStart:], raw.RuleProvider) || taken[vpsAIGroup] {
		return result
	}
	aiNames := make([]string, 0, len(smart))
	for _, name := range smart {
		if !vpsAIRefusedLine(name) {
			aiNames = append(aiNames, name)
		}
	}
	for _, name := range smart {
		if vpsAIRefusedLine(name) {
			aiNames = append(aiNames, name)
		}
	}
	raw.ProxyGroup = append(raw.ProxyGroup, map[string]any{
		"name":               vpsAIGroup,
		"type":               "fallback",
		"proxies":            aiNames,
		"url":                vpsAIProbeURL,
		"expected-status":    vpsAIProbeStatus,
		"interval":           120,
		"timeout":            4000,
		"max-failed-times":   3,
		"failure-threshold":  3,
		"recovery-threshold": 3,
		"lazy":               true,
	})
	result.addedGroups++
	rules := make([]string, 0, len(vpsAIDomains)+len(raw.Rule))
	rules = append(rules, raw.Rule[:subStart]...)
	for _, d := range vpsAIDomains {
		rules = append(rules, "DOMAIN-SUFFIX,"+d+","+vpsAIGroup)
	}
	raw.Rule = append(rules, raw.Rule[subStart:]...)
	result.addedRules = len(vpsAIDomains)
	return result
}

var (
	vpsMainlandWords  = []string{"回国", "回國", "大陆", "大陸"}
	vpsAIRefusedWords = []string{"🇭🇰", "🇲🇴", "🇷🇺", "香港", "澳门", "澳門", "俄罗斯", "俄羅斯", "莫斯科",
		"沪港", "深港", "广港", "京港", "杭港", "莞港"}
)

func vpsMainlandLine(name string) bool {
	for _, word := range vpsMainlandWords {
		if strings.Contains(name, word) {
			return true
		}
	}
	// Some panels flag Taiwan lines with 🇨🇳.
	return strings.Contains(name, "🇨🇳") && !strings.Contains(name, "台") &&
		!vpsNameHasToken(name, "tw", "twn", "taiwan")
}

// Regions the AI sites refuse; claude_check.dart's _unsupported lists them by code.
// Only the starting order: the group's check (vpsAIProbeURL) finds the lines
// actually refused, whatever they are called.
func vpsAIRefusedLine(name string) bool {
	for _, word := range vpsAIRefusedWords {
		if strings.Contains(name, word) {
			return true
		}
	}
	return vpsNameHasToken(name, "hk", "hkg", "hongkong", "macau", "macao", "ru", "russia", "moscow") ||
		containsFoldASCII(name, "hong kong")
}

func containsFoldASCII(s, lowerSub string) bool {
	if len(s) < len(lowerSub) {
		return false
	}
	for i := 0; i <= len(s)-len(lowerSub); i++ {
		if equalFoldASCII(s[i:i+len(lowerSub)], lowerSub) {
			return true
		}
	}
	return false
}

func equalFoldASCII(s, lower string) bool {
	if len(s) != len(lower) {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			c += 'a' - 'A'
		}
		if c != lower[i] {
			return false
		}
	}
	return true
}

var (
	vpsInfoCJKWords = []string{
		"剩余", "剩餘", "已用", "到期", "过期", "過期", "有效期",
		"重置", "官网", "官網", "网址", "網址", "域名", "公告",
		"套餐", "客服", "群组", "群組", "频道", "頻道",
	}
	vpsInfoASCIIWords = []string{
		"traffic", "remaining", "expir", "reset", "website", "telegram",
	}
)

func hasTrafficLabel(name string) bool {
	s := name
	for {
		idx := strings.Index(s, "流量")
		if idx < 0 {
			return false
		}
		rest := s[idx+len("流量"):]
		for len(rest) > 0 {
			r, size := utf8.DecodeRuneInString(rest)
			if r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == '\f' || r == '\v' {
				rest = rest[size:]
				continue
			}
			if r == ':' || r == '：' {
				return true
			}
			break
		}
		s = s[idx+len("流量"):]
	}
}

func vpsInfoLine(name string) bool {
	for _, word := range vpsInfoCJKWords {
		if strings.Contains(name, word) {
			return true
		}
	}
	if strings.Contains(name, "流量") && hasTrafficLabel(name) {
		return true
	}
	for _, word := range vpsInfoASCIIWords {
		if containsFoldASCII(name, word) {
			return true
		}
	}
	return vpsNameHasToken(name, "tg")
}

func vpsNameHasToken(name string, tokens ...string) bool {
	isLetter := func(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }
	for i := 0; i < len(name); {
		if !isLetter(name[i]) {
			i++
			continue
		}
		j := i
		for j < len(name) && isLetter(name[j]) {
			j++
		}
		word := name[i:j]
		for _, tok := range tokens {
			if equalFoldASCII(word, tok) {
				return true
			}
		}
		i = j
	}
	return false
}

// Every group the smart line adds is lazy: it is tested only while traffic
// goes through it. Each test is a handshake and a request through the user's
// own line, billed to their traffic, so an idle computer should not test
// every line every minute. After an idle spell a line that died meanwhile
// fails max-failed-times dials, which starts a check at once.

var vpsStemSplit = regexp.MustCompile(`^(.*?\S)(?:\s*[·|｜]\s*|\s+[-–—/]\s+)([^·|｜]+)$`)

var vpsProtocolWords = []string{
	"reality", "vless", "vmess", "trojan", "anytls", "hysteria", "hy2", "tuic",
	"shadowsocks", "wireguard", "ipv4", "ipv6",
}

// vpsMayShareServer is false for two different addresses of one family and
// for two different host names: nothing says two names lead to one machine,
// and a server group that joined two would move its exit IP between them
// (#296). A name and an address may be one server, as our panel lists a
// server's IPv6 lines by address and its others by name.
func vpsMayShareServer(a, b string) bool {
	if a == b {
		return true
	}
	x, errA := netip.ParseAddr(strings.Trim(a, "[]"))
	y, errB := netip.ParseAddr(strings.Trim(b, "[]"))
	if errA != nil && errB != nil {
		// A line whose address is unknown has the name's placeholder.
		return strings.HasPrefix(a, "\x00") || strings.HasPrefix(b, "\x00")
	}
	if errA != nil || errB != nil {
		return true
	}
	x, y = x.Unmap(), y.Unmap()
	return x == y || x.Is4() != y.Is4()
}

func hasStemSeparator(s string) bool {
	return strings.ContainsAny(s, "|-/") ||
		strings.Contains(s, "·") ||
		strings.Contains(s, "｜") ||
		strings.Contains(s, "–") ||
		strings.Contains(s, "—")
}

func splitLastASCIIOrUnicodeSpace(s string) (head, tail string, ok bool) {
	i := len(s)
	for i > 0 {
		r, size := utf8.DecodeLastRuneInString(s[:i])
		if r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == '\f' || r == '\v' {
			break
		}
		i -= size
	}
	if i == 0 || i == len(s) {
		return "", "", false
	}
	tail = s[i:]
	j := i
	for j > 0 {
		r, size := utf8.DecodeLastRuneInString(s[:j])
		if r != ' ' && r != '\t' && r != '\n' && r != '\r' && r != '\f' && r != '\v' {
			break
		}
		j -= size
	}
	if j == 0 {
		return "", "", false
	}
	return s[:j], tail, true
}

// vpsLineStem is a line's name without the protocol parts at its end:
// "US1 · 1.0x · TUIC-v5-IPv6" → "US1 · 1.0x", and our own panel's
// "Tokyo ×2 Hysteria2 IPv6" → "Tokyo ×2". A name with none comes back whole.
func vpsLineStem(name string) string {
	stem := strings.TrimSpace(name)
	for {
		if hasStemSeparator(stem) {
			if m := vpsStemSplit.FindStringSubmatch(stem); m != nil && vpsProtocolPart(m[2]) {
				stem = m[1]
				continue
			}
		}
		// Our panel names a line "<server> <protocol>[ IPv6]", with plain spaces.
		if head, tail, ok := splitLastASCIIOrUnicodeSpace(stem); ok && vpsProtocolPart(tail) {
			stem = head
			continue
		}
		return stem
	}
}

func vpsProtocolPart(tail string) bool {
	tail = strings.TrimSpace(tail)
	if equalFoldASCII(tail, "ss") || equalFoldASCII(tail, "wg") || equalFoldASCII(tail, "v4") || equalFoldASCII(tail, "v6") {
		return true
	}
	for _, word := range vpsProtocolWords {
		if containsFoldASCII(tail, word) {
			return true
		}
	}
	return false
}

// vpsServerGroup is what the smart line lists for one server's lines: the
// line itself when it is the only one, else a hidden group that uses the
// fastest of them. Every line of a server leaves by the same exit IP, so
// moving between its protocols, or between its IPv4 and IPv6 addresses, is
// safe: where a carrier sends IPv4 around the world (China Mobile to
// Singapore through Los Angeles) the IPv6 line is used, and where UDP is
// blocked, Reality. A fixed order (the subscription's fallback groups) would
// keep the slow one while it still answers.
func vpsServerGroup(raw *config.RawConfig, names []string) string {
	return vpsServerGroupWithTaken(raw, vpsTakenSet(raw), names, vpsLineStem(names[0]))
}

func vpsServerGroupWithTaken(raw *config.RawConfig, taken map[string]bool, names []string, stem string) string {
	if len(names) == 1 {
		return names[0]
	}
	if stem == names[0] {
		// No protocol part to take off: what the names share ("SG-HY2",
		// "SG-REALITY" → "SG").
		prefix := names[0]
		for _, n := range names[1:] {
			for !strings.HasPrefix(n, prefix) {
				_, size := utf8.DecodeLastRuneInString(prefix)
				prefix = prefix[:len(prefix)-size]
			}
		}
		if prefix = strings.TrimRight(prefix, " -_·|/"); prefix != "" {
			stem = prefix
		}
	}
	name := stem
	for i := 1; name == vpsSmartGroup || taken[name]; i++ {
		name = "⚡ " + stem
		if i > 1 {
			name = fmt.Sprintf("⚡ %s (%d)", stem, i)
		}
	}
	taken[name] = true
	raw.ProxyGroup = append(raw.ProxyGroup, vpsInServerGroup(name, names, true))
	return name
}

// How much faster (ms) another line of the same server has to answer before
// the group moves to it: enough that it does not flap between two lines that
// are about as fast, small next to a detour.
const vpsInServerTolerance = 50

func vpsInServerGroup(name string, lines []string, hidden bool) map[string]any {
	g := map[string]any{
		"name":             name,
		"type":             "url-test",
		"proxies":          slices.Clone(lines),
		"url":              vpsProbeURL,
		"interval":         120,
		"tolerance":        vpsInServerTolerance,
		"timeout":          2500,
		"max-failed-times": 2,
		"lazy":             true,
	}
	if hidden {
		g["hidden"] = true
	}
	return g
}

func vpsServerFailover(name string, servers []string) map[string]any {
	return map[string]any{
		"name":             name,
		"type":             "fallback",
		"proxies":          servers,
		"url":              vpsProbeURL,
		"interval":         120,
		"timeout":          2500,
		"max-failed-times": 2,
		"lazy":             true,
	}
}

// One server alone still gets its tier's group: the tier is what tells the
// smart line over tiers from one between servers (vps2vpn_hold.go).
func vpsServersInOrder(raw *config.RawConfig, name string, servers []string) string {
	return vpsServersInOrderWithTaken(raw, vpsTakenSet(raw), name, servers)
}

func vpsServersInOrderWithTaken(raw *config.RawConfig, taken map[string]bool, name string, servers []string) string {
	stem := name
	for i := 2; taken[name]; i++ {
		name = fmt.Sprintf("%s (%d)", stem, i)
	}
	taken[name] = true
	g := vpsServerFailover(name, servers)
	g["hidden"] = true
	raw.ProxyGroup = append(raw.ProxyGroup, g)
	return name
}

// mihomo's built-in outbounds, which are no proxy line.
func vpsBuiltinOutbound(name string) bool {
	switch strings.ToUpper(strings.TrimSpace(name)) {
	case "DIRECT", "REJECT", "REJECT-DROP", "PASS", "PASS-RULE", "COMPATIBLE":
		return true
	}
	return false
}

// vpsMainSelector finds the main selector. It is where the final MATCH rule
// leads, through select groups that start with another select group
// ("Final" -> "Proxy"); without one, the first select group whose own first
// choice is a proxy. A select group that starts with DIRECT or REJECT (a
// "domestic" or "ads" group) would otherwise send that traffic out, and one
// ahead of the main group may serve only some rules (#288). It returns -1
// when there is none.
func vpsMainSelector(groups []map[string]any, rules []string) (int, []any) {
	i, members, _ := vpsMainRoute(groups, rules)
	return i, members
}

// mihomo expands providers after explicit members. Both generated groups
// would bypass the subscription's filters by using all static lines.
func vpsMainRoute(groups []map[string]any, rules []string) (int, []any, bool) {
	byName := map[string]int{}
	for i, g := range groups {
		if name, ok := g["name"].(string); ok {
			if _, seen := byName[name]; !seen {
				byName[name] = i
			}
		}
	}
	main := -1
	var choices []any
	if target := vpsMatchTarget(rules); target != "" {
		seen := map[int]bool{}
		for i, ok := byName[target]; ok && !seen[i]; i, ok = byName[target] {
			seen[i] = true
			if !strings.EqualFold(fmt.Sprint(groups[i]["type"]), "select") {
				if vpsPreserveRoute(groups, byName, i) {
					return main, choices, true
				}
				break
			}
			members, valid := vpsSelectMembers(groups[i])
			if valid && vpsPreserveGroup(groups[i]) {
				return i, members, true
			}
			if !valid || len(members) == 0 || vpsBuiltinOutbound(fmt.Sprint(members[0])) {
				break
			}
			main, choices = i, members
			target = fmt.Sprint(members[0])
		}
	}
	if main >= 0 {
		return main, choices, false
	}
	for i, g := range groups {
		if strings.ToLower(fmt.Sprint(g["type"])) != "select" {
			continue
		}
		members, valid := vpsSelectMembers(g)
		if !valid {
			continue
		}
		if len(members) > 0 && vpsBuiltinOutbound(fmt.Sprint(members[0])) {
			continue
		}
		return i, members, vpsPreserveRoute(groups, byName, i)
	}
	return -1, nil, false
}

// Automatic groups can switch to any member. A selector starts on its first choice.
func vpsPreserveRoute(groups []map[string]any, byName map[string]int, start int) bool {
	seen := map[int]bool{start: true}
	pending := []int{start}
	for len(pending) > 0 {
		i := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		g := groups[i]
		if vpsPreserveGroup(g) {
			return true
		}
		members, _ := vpsSelectMembers(g)
		if len(members) > 1 && strings.EqualFold(fmt.Sprint(g["type"]), "select") {
			members = members[:1]
		}
		for _, member := range members {
			if child, ok := byName[fmt.Sprint(member)]; ok && !seen[child] {
				seen[child] = true
				pending = append(pending, child)
			}
		}
	}
	return false
}

func vpsPreserveGroup(g proxyFields) bool {
	if len(g.list("use")) != 0 || g.str("filter") != "" || g.str("exclude-filter") != "" ||
		g.str("exclude-type") != "" || g.str("default-selected") != "" {
		return true
	}
	for _, key := range []string{"include-all", "include-all-proxies", "include-all-providers"} {
		switch g.str(key) {
		case "", "0", "false":
		default:
			return true
		}
	}
	return false
}

func vpsSelectMembers(g map[string]any) ([]any, bool) {
	switch values := g["proxies"].(type) {
	case nil:
		return nil, true
	case []any:
		return values, true
	case []string:
		members := make([]any, 0, len(values))
		for _, name := range values {
			members = append(members, name)
		}
		return members, true
	}
	return nil, false
}

// vpsMatchTarget is the target of the last top-level MATCH rule, or "".
func vpsMatchTarget(rules []string) string {
	for i := len(rules) - 1; i >= 0; i-- {
		kind, rest, ok := strings.Cut(rules[i], ",")
		if !ok || !strings.EqualFold(strings.TrimSpace(kind), "MATCH") {
			continue
		}
		target, _, _ := strings.Cut(rest, ",")
		return strings.TrimSpace(target)
	}
	return ""
}
