package core

import (
	"sync"
	"time"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

// mihomo announces a connection only as it opens, and has no hook for its
// close; the request list learns the traffic that follows from these reports.
const requestTrafficInterval = time.Second

// A full bulk queue drops a report; a closed request holds its connection only this many retries.
const requestTrafficCloseRetries = 5

// A queued report can still be pushed out of the shared bulk queue by later
// log and request events, or lost with a dropped IPC frame, and a closed
// request has no later report to heal it. Its final totals (absolute, so a
// repeat is harmless) go out on this many rounds before it is forgotten.
const requestTrafficFinalReports = 3

type RequestTraffic struct {
	Id       string `json:"id"`
	Upload   int64  `json:"upload"`
	Download int64  `json:"download"`
}

type watchedRequest struct {
	tracker  statistic.Tracker
	upload   int64
	download int64
	// The tracker is announced before the manager stores it, so a request
	// missing from the manager on its first report may still be opening.
	fresh         bool
	closedReports int
}

type requestTrafficWatch struct {
	mu       sync.Mutex
	requests map[string]*watchedRequest
	updated  []*watchedRequest
	running  bool
}

var currentRequestTraffic = requestTrafficWatch{
	requests: map[string]*watchedRequest{},
}

func (w *requestTrafficWatch) add(tracker statistic.Tracker) (start bool) {
	info := tracker.Info()
	w.mu.Lock()
	defer w.mu.Unlock()
	w.requests[tracker.ID()] = &watchedRequest{
		tracker:  tracker,
		upload:   info.UploadTotal.Load(),
		download: info.DownloadTotal.Load(),
		fresh:    true,
	}
	start = !w.running
	w.running = true
	return start
}

func (w *requestTrafficWatch) collect(
	isOpen func(id string) bool,
	queue func([]RequestTraffic) (queued bool),
) (watching bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	var changed []RequestTraffic
	w.updated = w.updated[:0]
	hasClosed := false
	for id, request := range w.requests {
		if request.closedReports > 0 || !request.fresh && !isOpen(id) {
			request.closedReports++
			hasClosed = true
		}
		request.fresh = false
		info := request.tracker.Info()
		upload, download := info.UploadTotal.Load(), info.DownloadTotal.Load()
		final := request.closedReports > 0 && request.closedReports <= requestTrafficFinalReports &&
			upload+download > 0
		if final || upload != request.upload || download != request.download {
			changed = append(changed, RequestTraffic{Id: id, Upload: upload, Download: download})
			w.updated = append(w.updated, request)
		}
	}
	queued := len(changed) == 0 || queue(changed)
	if queued {
		for i, traffic := range changed {
			request := w.updated[i]
			request.upload, request.download = traffic.Upload, traffic.Download
		}
	}
	if len(w.updated) > 0 {
		clear(w.updated)
		w.updated = w.updated[:0]
	}
	if hasClosed {
		for id, request := range w.requests {
			done := request.closedReports >= requestTrafficFinalReports || request.upload+request.download == 0
			if request.closedReports > 0 && (done && queued || request.closedReports > requestTrafficCloseRetries) {
				delete(w.requests, id)
			}
		}
	}
	w.running = len(w.requests) > 0
	return w.running
}

func (w *requestTrafficWatch) clearIfUnheard() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	if wantsEvents(requestEvents) {
		return false
	}
	clear(w.requests)
	w.running = false
	return true
}

func watchRequestTraffic(tracker statistic.Tracker) {
	if currentRequestTraffic.add(tracker) {
		go runRequestTrafficWatch()
	}
}

func runRequestTrafficWatch() {
	ticker := time.NewTicker(requestTrafficInterval)
	defer ticker.Stop()
	for range ticker.C {
		if currentRequestTraffic.clearIfUnheard() {
			return
		}
		watching := currentRequestTraffic.collect(
			func(id string) bool {
				return statistic.DefaultManager.Get(id) != nil
			},
			func(changed []RequestTraffic) bool {
				return sendMessage(RequestTrafficMessage, changed)
			},
		)
		if !watching {
			return
		}
	}
}
