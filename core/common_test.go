package core

import (
	"encoding/json"
	"errors"
	"go/ast"
	"go/parser"
	"go/token"
	"strconv"
	"testing"

	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/constant"
	cp "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/listener/inner"
	"github.com/metacubex/mihomo/tunnel"
)

// keepTunnel restores the tunnel, the inner one later rule set downloads dial through included.
func keepTunnel(t *testing.T) {
	own := inner.GetTunnel()
	mode, status := tunnel.Mode(), tunnel.Status()
	proxies, providers := tunnel.Proxies(), tunnel.Providers()
	rules, ruleProviders := tunnel.Rules(), tunnel.RuleProviders()
	t.Cleanup(func() {
		inner.New(own)
		tunnel.UpdateProxies(proxies, providers)
		tunnel.UpdateRules(rules, nil, ruleProviders)
		tunnel.SetMode(mode)
		switch status {
		case tunnel.Suspend:
			tunnel.OnSuspend()
		case tunnel.Inner:
			tunnel.OnInnerLoading()
		case tunnel.Running:
			tunnel.OnRunning()
		}
	})
}

func issueAt(issues []ValidationIssue, count int) []string {
	messages := make([]string, count)
	for _, issue := range issues {
		messages[issue.Index] = issue.Message
	}
	return messages
}

func TestToExternalProviderRejectsUnsupportedProvider(t *testing.T) {
	provider, err := toExternalProvider(nil)

	if err == nil {
		t.Fatal("toExternalProvider accepted a provider it cannot describe")
	}
	if provider != nil {
		t.Errorf("provider = %+v, want nil alongside the error", provider)
	}
}

func TestMethodCallDecodeArgumentsRejectsEmptyPayload(t *testing.T) {
	tests := map[string]json.RawMessage{
		"empty": nil,
		"null":  json.RawMessage("null"),
	}

	for name, arguments := range tests {
		t.Run(name, func(t *testing.T) {
			call := MethodCall{Method: configValidateMethod, Arguments: arguments}
			target := ""

			err := call.decodeArguments(&target)

			if err == nil {
				t.Fatal("decodeArguments accepted a missing payload")
			}
			if err.Error() != "missing arguments" {
				t.Errorf("error = %v, want \"missing arguments\"", err)
			}
		})
	}
}

func TestMethodCallDecodeArgumentsReadsAnObject(t *testing.T) {
	call := MethodCall{
		Method:    configValidateMethod,
		Arguments: json.RawMessage(`{"path":"/tmp/config.yaml"}`),
	}
	var target PathParams

	if err := call.decodeArguments(&target); err != nil {
		t.Fatalf("decodeArguments error: %v", err)
	}
	if target.Path != "/tmp/config.yaml" {
		t.Errorf("target = %+v, want /tmp/config.yaml", target)
	}
}

func TestSideLoadParamsMatchesTheWirePayload(t *testing.T) {
	params := SideLoadParams{}

	if err := json.Unmarshal([]byte(`{"name":"rules","data":"payload"}`), &params); err != nil {
		t.Fatalf("decode error: %v", err)
	}

	if params.Name != "rules" || params.Data != "payload" {
		t.Errorf("params = %+v, want {rules payload}", params)
	}
}

func TestSideUpdateExternalProviderRejectsUnsupportedProvider(t *testing.T) {
	if err := sideUpdateExternalProvider(nil, []byte("payload")); err == nil {
		t.Fatal("sideUpdateExternalProvider accepted a provider it cannot side-load")
	}
}

func coreMethodConstants(t *testing.T) []CoreMethod {
	t.Helper()
	fileSet := token.NewFileSet()
	file, err := parser.ParseFile(fileSet, "protocol.go", nil, 0)
	if err != nil {
		t.Fatalf("parse protocol.go: %v", err)
	}

	var methods []CoreMethod
	ast.Inspect(file, func(node ast.Node) bool {
		spec, ok := node.(*ast.ValueSpec)
		if !ok {
			return true
		}
		typeName, ok := spec.Type.(*ast.Ident)
		if !ok || typeName.Name != "CoreMethod" {
			return true
		}
		for _, value := range spec.Values {
			literal, ok := value.(*ast.BasicLit)
			if !ok || literal.Kind != token.STRING {
				continue
			}
			unquoted, err := strconv.Unquote(literal.Value)
			if err != nil {
				t.Fatalf("unquote %s: %v", literal.Value, err)
			}
			methods = append(methods, CoreMethod(unquoted))
		}
		return true
	})

	if len(methods) == 0 {
		t.Fatal("found no CoreMethod constants; the parser lost track of protocol.go")
	}
	return methods
}

const mitmAbsent = "this core has no MITM, so it answers not_implemented"

func TestEveryCoreMethodConstantIsDispatchable(t *testing.T) {
	notDispatched := map[CoreMethod]string{
		messageMethod:                 "core-to-host event envelope, never received",
		coreCrashMethod:               "handled by the dispatcher so it bypasses panic recovery",
		mitmCertificateMethod:         mitmAbsent,
		mitmGenerateCertificateMethod: mitmAbsent,
		mitmValidateMethod:            mitmAbsent,
		mitmIssueCertificateMethod:    mitmAbsent,
		mitmRunScriptMethod:           mitmAbsent,
		mitmExchangesMethod:           mitmAbsent,
		mitmExchangeMethod:            mitmAbsent,
		mitmBodyMethod:                mitmAbsent,
	}

	for _, method := range coreMethodConstants(t) {
		if reason, expected := notDispatched[method]; expected {
			if _, exists := methodHandlers[method]; exists {
				t.Errorf("method %s has a handler but is documented as %s", method, reason)
			}
			continue
		}
		if _, exists := methodHandlers[method]; !exists {
			t.Errorf("method %s has no handler and would answer not_implemented", method)
		}
	}
}

// fakeProxyProvider and fakeRuleProvider stand in for the mihomo providers the
// tunnel holds. Only the name and the vehicle type matter to the lookup; the
// rest of each interface is here because the tunnel maps are typed.
type fakeProxyProvider struct {
	name    string
	vehicle cp.VehicleType
}

func (f *fakeProxyProvider) Name() string                { return f.name }
func (f *fakeProxyProvider) VehicleType() cp.VehicleType { return f.vehicle }
func (f *fakeProxyProvider) Type() cp.ProviderType       { return cp.Proxy }
func (f *fakeProxyProvider) Initial() error              { return nil }
func (f *fakeProxyProvider) Update() error               { return nil }
func (f *fakeProxyProvider) Proxies() []constant.Proxy   { return nil }
func (f *fakeProxyProvider) Count() int                  { return 0 }
func (f *fakeProxyProvider) Touch()                      {}
func (f *fakeProxyProvider) HealthCheck()                {}
func (f *fakeProxyProvider) Version() uint32             { return 0 }
func (f *fakeProxyProvider) RegisterHealthCheckTask(string, utils.IntRanges[uint16], string, uint) {
}
func (f *fakeProxyProvider) HealthCheckURL() string { return "" }

type fakeRuleProvider struct {
	name    string
	vehicle cp.VehicleType
}

func (f *fakeRuleProvider) Name() string                { return f.name }
func (f *fakeRuleProvider) VehicleType() cp.VehicleType { return f.vehicle }
func (f *fakeRuleProvider) Type() cp.ProviderType       { return cp.Rule }
func (f *fakeRuleProvider) Initial() error              { return nil }
func (f *fakeRuleProvider) Update() error               { return nil }
func (f *fakeRuleProvider) Behavior() cp.RuleBehavior   { return cp.Domain }
func (f *fakeRuleProvider) Count() int                  { return 0 }
func (f *fakeRuleProvider) Match(*constant.Metadata, constant.RuleMatchHelper) bool {
	return false
}
func (f *fakeRuleProvider) Strategy() any { return nil }

// The unit tests never apply a config, so the tunnel starts empty and restoring
// it to empty is restoring what was there.
func withTunnelProviders(
	t *testing.T,
	proxyProviders map[string]cp.ProxyProvider,
	ruleProviders map[string]cp.RuleProvider,
) {
	t.Helper()
	tunnel.UpdateProxies(nil, proxyProviders)
	tunnel.UpdateRules(nil, nil, ruleProviders)
	t.Cleanup(func() {
		tunnel.UpdateProxies(nil, nil)
		tunnel.UpdateRules(nil, nil, nil)
	})
}

func TestExternalProvidersSkipsInlineProviders(t *testing.T) {
	withTunnelProviders(t,
		map[string]cp.ProxyProvider{
			"subscription": &fakeProxyProvider{name: "subscription", vehicle: cp.HTTP},
			"inline":       &fakeProxyProvider{name: "inline", vehicle: cp.Compatible},
		},
		map[string]cp.RuleProvider{
			"ruleset": &fakeRuleProvider{name: "ruleset", vehicle: cp.HTTP},
		},
	)

	providers := externalProviders()

	for _, p := range providers {
		if p.Name() == "inline" {
			t.Error("a compatible provider was reported as externally updatable")
		}
	}
	if len(providers) != 2 {
		t.Errorf("externalProviders() = %d entries, want subscription and ruleset", len(providers))
	}
}

func TestLookupExternalProviderFollowsAConfigReplacement(t *testing.T) {
	tunnel.UpdateProxies(nil, map[string]cp.ProxyProvider{
		"first": &fakeProxyProvider{name: "first", vehicle: cp.HTTP},
	})
	t.Cleanup(func() { tunnel.UpdateProxies(nil, nil) })

	if _, err := lookupExternalProvider("first", ""); err != nil {
		t.Fatal("the installed provider was not found")
	}

	tunnel.UpdateProxies(nil, map[string]cp.ProxyProvider{
		"second": &fakeProxyProvider{name: "second", vehicle: cp.HTTP},
	})

	if _, err := lookupExternalProvider("first", ""); err == nil {
		t.Error("a provider the tunnel no longer holds is still reachable, so updating it writes to disk for nothing")
	}
	if _, err := lookupExternalProvider("second", ""); err != nil {
		t.Error("the replacement provider is not reachable")
	}
}

func TestLookupExternalProviderRejectsInlineAndUnknownNames(t *testing.T) {
	withTunnelProviders(t,
		map[string]cp.ProxyProvider{
			"inline": &fakeProxyProvider{name: "inline", vehicle: cp.Compatible},
		},
		nil,
	)

	if _, err := lookupExternalProvider("inline", ""); err == nil {
		t.Error("an inline provider is not externally updatable but was handed out")
	}
	if _, err := lookupExternalProvider("missing", ""); err == nil {
		t.Error("an unknown name resolved to a provider")
	}
}

// Proxy and rule providers have separate namespaces in mihomo, so one name can
// stand for two providers; both are listed and each is reached by its type (#314).
func TestSameNamedProxyAndRuleProvidersStayApart(t *testing.T) {
	const shared = "same-name"
	proxyProvider := &fakeProxyProvider{name: shared, vehicle: cp.HTTP}
	ruleProvider := &fakeRuleProvider{name: shared, vehicle: cp.HTTP}
	withTunnelProviders(t,
		map[string]cp.ProxyProvider{shared: proxyProvider},
		map[string]cp.RuleProvider{shared: ruleProvider},
	)

	if got := len(externalProviders()); got != 2 {
		t.Fatalf("externalProviders() = %d entries, want both providers", got)
	}
	if found, err := lookupExternalProvider(shared, "Proxy"); err != nil || found != cp.Provider(proxyProvider) {
		t.Errorf("the Proxy lookup = %v, %v; want the proxy provider", found, err)
	}
	if found, err := lookupExternalProvider(shared, "Rule"); err != nil || found != cp.Provider(ruleProvider) {
		t.Errorf("the Rule lookup = %v, %v; want the rule provider", found, err)
	}
	if _, err := lookupExternalProvider(shared, ""); !errors.Is(err, errProviderAmbiguous) {
		t.Errorf("a name-only lookup = %v, want it refused as ambiguous rather than picking one", err)
	}
	methodError := asMethodError(handleUpdateExternalProvider(ProviderParams{Name: shared}))
	if methodError == nil || methodError.Code != "provider_ambiguous" {
		t.Errorf("a name-only update = %v, want provider_ambiguous", methodError)
	}
	if err := handleUpdateExternalProvider(ProviderParams{Name: shared, Type: "Proxy"}); err != nil {
		t.Errorf("updating the proxy provider by type failed: %v", err)
	}
}
