package core

import (
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
	mihomoHttp "github.com/metacubex/mihomo/component/http"
	"github.com/metacubex/mihomo/component/proxydialer"
	"github.com/metacubex/mihomo/component/updater"
	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// A bare development checkout can still have the name-only hook. Packaged
// builds install the scoped hook after applying the pinned Core patches.
type scopedURLTestHook interface {
	SetScoped(func(*adapter.Proxy, string, uint16, bool))
}

func publishHealthDelay(proxy *adapter.Proxy, url string, delay uint16, timedOut bool) {
	// A provider can replace a same-name node while the old check is dialing.
	// Manual probes already have a scoped reply, so never emit a duplicate.
	if proxy == nil || !hasEventListener() || manualProbeActive(delayProbeKey{proxy.Name(), url}) ||
		lookupProxy(proxy.Name()) != proxy {
		return
	}
	sendMessage(DelayMessage, &Delay{
		Url: url, Name: proxy.Name(), Value: delayValue(delay, timedOut), EndpointTag: endpointTag(proxy),
	})
}

func init() {
	mihomoHttp.TLSConfigHook = relaxCertVerify
	if hook, ok := any(&adapter.UrlTestHook).(scopedURLTestHook); ok {
		hook.SetScoped(publishHealthDelay)
	} else {
		adapter.UrlTestHook = func(url string, name string, delay uint16, timedOut bool) {
			proxy, _ := lookupProxy(name).(*adapter.Proxy)
			publishHealthDelay(proxy, url, delay, timedOut)
		}
	}
	statistic.DefaultRequestNotify = func(c statistic.Tracker) {
		notifyProbeRoute(c)
		if wantsEvents(requestEvents) {
			sendMessage(RequestMessage, c)
			watchRequestTraffic(c)
		}
	}
	dns.DefaultQueryNotify = func(record dns.QueryRecord) {
		if wantsEvents(dnsEvents) {
			sendMessage(DnsMessage, newDnsQuery(record))
		}
	}
	executor.DefaultProviderLoadedHook = func(providerName string) {
		scheduleReclaimOwnership()
		scheduleLoadMemoryRelease()
		sendMessage(LoadedMessage, providerName)
	}
	updater.GeoUpdateHook = onGeoUpdate
	proxydialer.DefaultLoopNotify = reportDialerLoop
}

// Every dial through a looping dialer fails; one report stands for the burst.
const dialerLoopReportInterval = 3 * time.Second

var dialerLoopReports sync.Map

func reportDialerLoop(proxyName string) {
	now := time.Now()
	if last, ok := dialerLoopReports.Load(proxyName); ok && now.Sub(last.(time.Time)) < dialerLoopReportInterval {
		return
	}
	dialerLoopReports.Store(proxyName, now)
	sendMessage(DialerLoopMessage, proxyName)
}
