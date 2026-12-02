package core

import (
	"crypto/rand"
	"encoding/hex"
	"sync"
)

// coreInstance names this Core process, so the host can tell the Core it
// asked for a network reset from one that replaced it (#227).
var coreInstance = newCoreInstance()

func newCoreInstance() string {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b[:])
}

// NetworkResetParams names one request for a full reset. The host sends the
// same Host and Seq again when it did not hear back, and Instance is the Core
// it meant, if it knows: another Core already started on the new network.
type NetworkResetParams struct {
	Host     string `json:"host"`
	Seq      uint64 `json:"seq"`
	Instance string `json:"instance"`
}

// NetworkResetState answers a reset request: which Core this is, and whether
// this call closed the connections. A request this Core already carried out,
// or one meant for another Core, is answered without doing it again.
type NetworkResetState struct {
	Instance string `json:"instance"`
	Applied  bool   `json:"applied"`
}

var networkResetLog struct {
	sync.Mutex
	host string
	seq  uint64
}

func handleNetworkResetRequest(params NetworkResetParams) NetworkResetState {
	state := NetworkResetState{Instance: coreInstance}
	if params.Instance != "" && params.Instance != coreInstance {
		return state
	}
	networkResetLog.Lock()
	defer networkResetLog.Unlock()
	if params.Host != "" && params.Host == networkResetLog.host && params.Seq <= networkResetLog.seq {
		return state
	}
	handleNetworkReset()
	if params.Host != "" {
		networkResetLog.host = params.Host
		networkResetLog.seq = params.Seq
	}
	state.Applied = true
	return state
}

// A host that sends no arguments asks for an unconditional reset.
func networkResetHandler(call *MethodCall) (any, error) {
	var params NetworkResetParams
	if len(call.Arguments) != 0 && string(call.Arguments) != "null" {
		decoded, err := decodeArguments[NetworkResetParams](call)
		if err != nil {
			return nil, err
		}
		params = decoded
	}
	return handleNetworkResetRequest(params), nil
}
