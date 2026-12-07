package core

import "sync/atomic"

// Request and DNS events fire per connection and per query. Only the pages
// that list them read them, so the UI says when it wants them (#396); until it
// does, a Core sends both, as it always did.
type eventTopic uint32

const (
	requestEvents eventTopic = 1 << iota
	dnsEvents

	allEventTopics = requestEvents | dnsEvents
)

var eventTopics atomic.Uint32

func init() {
	eventTopics.Store(uint32(allEventTopics))
}

func wantsEvents(topic eventTopic) bool {
	return hasEventListener() && eventTopics.Load()&uint32(topic) != 0
}

// A new UI starts from the old behaviour and declares what it wants.
func resetEventTopics() {
	eventTopics.Store(uint32(allEventTopics))
}

func handleSetEventTopics(params EventTopicsParams) bool {
	var topics eventTopic
	if params.Requests {
		topics |= requestEvents
	}
	if params.Dns {
		topics |= dnsEvents
	}
	// The request traffic watch notices on its next tick and stops.
	eventTopics.Store(uint32(topics))
	return true
}
