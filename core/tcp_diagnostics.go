package main

import (
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/common/observable"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
)

const slowTCP = 2 * time.Second

// Use the same opt-in and transport as the ordinary log stream. A full UI
// queue must never hold up a dial or a relay.
type logCapture struct {
	logs    observable.Subscription[log.Event]
	timings chan tunnel.TCPDiagnostic
	stopped atomic.Bool
}

var (
	captureMu sync.Mutex
	capture   *logCapture
)

func handleStartLog() {
	captureMu.Lock()
	defer captureMu.Unlock()
	if capture != nil {
		return
	}
	c := &logCapture{logs: log.Subscribe(), timings: make(chan tunnel.TCPDiagnostic, 128)}
	capture = c
	tunnel.SetTCPDiagnosticHook(c.offer)
	go c.forward()
}

func handleStopLog() {
	captureMu.Lock()
	defer captureMu.Unlock()
	if capture == nil {
		return
	}
	capture.stopped.Store(true)
	tunnel.SetTCPDiagnosticHook(nil)
	log.UnSubscribe(capture.logs)
	capture = nil
}

func (c *logCapture) offer(d tunnel.TCPDiagnostic) {
	if c.stopped.Load() || !includeTiming(d, log.Level()) {
		return
	}
	select {
	case c.timings <- d:
	default:
	}
}

func (c *logCapture) forward() {
	for {
		var event log.Event
		select {
		case data, ok := <-c.logs:
			if !ok {
				return
			}
			event = data
		case d := <-c.timings:
			if !includeTiming(d, log.Level()) {
				continue
			}
			event = timingEvent(d)
		}
		if !c.stopped.Load() && event.LogLevel >= log.Level() {
			sendMessage(Message{Type: LogMessage, Data: event})
		}
	}
}

// Ignore client think time when deciding whether a reply was slow.
func timingLevel(d tunnel.TCPDiagnostic) log.LogLevel {
	if d.Outcome == "rejected" {
		return log.DEBUG
	}
	if d.Failure != "" || d.LastRetry != "" || d.Attempts > 1 ||
		(d.ResolveResult != "skipped" && d.ResolveResult != "ok") ||
		(d.Outcome != "reply" && d.Outcome != "no_payload") ||
		d.Setup >= slowTCP || (d.FirstUpload >= 0 && d.FirstReply-d.FirstUpload >= slowTCP) {
		return log.ERROR
	}
	return log.INFO
}

func includeTiming(d tunnel.TCPDiagnostic, level log.LogLevel) bool {
	return level != log.SILENT && timingLevel(d) >= level
}

func timingEvent(d tunnel.TCPDiagnostic) log.Event {
	var s strings.Builder
	fmt.Fprintf(&s, "[TCP timing] %s %s", d.Started.UTC().Format("15:04:05.000Z"), d.Outcome)
	if len(d.Request) >= 8 {
		fmt.Fprintf(&s, " #%s", d.Request[:8])
	}
	if d.Failure != "" {
		fmt.Fprintf(&s, " cause=%s", d.Failure)
	}
	if d.LastRetry != "" {
		fmt.Fprintf(&s, " last_error=%s", d.LastRetry)
	}
	fmt.Fprintf(&s, " target=%08x rule=%s route=%08x exit=%08x", d.Target, d.Rule, d.Route, d.Exit)
	fmt.Fprintf(&s, " pre=%dms dns=%dms(%s,%s) match=%dms", d.Preprocess.Milliseconds(), d.Resolve.Milliseconds(), d.ResolveResult, d.Cache, d.Match.Milliseconds())
	fmt.Fprintf(&s, " dial=%dms(incl_dns=%dms,%s) attempts=%d retry_wait=%dms peek=%dms early=%dms setup=%dms",
		d.Dial.Milliseconds(), d.DialDNS.Milliseconds(), d.DialCache, d.Attempts, d.RetryWait.Milliseconds(), d.WaitPeek.Milliseconds(), d.EarlyWrite.Milliseconds(), d.Setup.Milliseconds())
	if d.FirstUpload >= 0 {
		fmt.Fprintf(&s, " first_up=%dms", d.FirstUpload.Milliseconds())
	}
	if d.FirstReply >= 0 {
		fmt.Fprintf(&s, " first_down=%dms", d.FirstReply.Milliseconds())
	}
	if d.FirstUpload >= 0 && d.FirstReply >= d.FirstUpload {
		fmt.Fprintf(&s, " reply_wait=%dms", (d.FirstReply - d.FirstUpload).Milliseconds())
	}
	fmt.Fprintf(&s, " total=%dms", d.Total.Milliseconds())
	return log.Event{LogLevel: timingLevel(d), Payload: s.String()}
}
