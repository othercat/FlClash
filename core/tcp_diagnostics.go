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
	logs        observable.Subscription[log.Event]
	timings     chan tunnel.TCPDiagnostic
	stopped     atomic.Bool
	links       chan log.Event
	dns         chan dnsEvent
	dnsSession  atomic.Pointer[dnsSession]
	wakeEnabled atomic.Bool
	wakeEpoch   atomic.Int64
	wakeStart   atomic.Int64
}

var (
	captureMu sync.Mutex
	capture   *logCapture
)

func handleStartLog() { configureLog(false) }

func observePower(asleep bool) {
	captureMu.Lock()
	defer captureMu.Unlock()
	phase := "wake"
	if asleep {
		phase = "sleep"
	}
	c := capture
	var epoch int64
	if c != nil && c.wakeEnabled.Load() {
		if asleep {
			c.wakeStart.Store(0)
		} else {
			c.wakeStart.Store(time.Now().UnixMilli())
		}
		epoch = c.wakeEpoch.Add(1)
	} else {
		c = nil
	}
	observeDNS(c, phase, epoch)
	startLinkMonitor(c, phase, epoch)
}

func configureLog(wake bool) {
	captureMu.Lock()
	defer captureMu.Unlock()
	if capture == nil {
		c := &logCapture{logs: log.Subscribe(), timings: make(chan tunnel.TCPDiagnostic, 128), links: make(chan log.Event, 32), dns: make(chan dnsEvent, 128)}
		capture = c
		tunnel.SetTCPDiagnosticHook(c.offer)
		go c.forward()
	}
	if capture.wakeEnabled.Swap(wake) != wake {
		capture.wakeStart.Store(0)
		epoch := capture.wakeEpoch.Add(1)
		observeDNS(capture, "armed", epoch)
		if wake {
			startLinkMonitor(capture, "armed", epoch)
		}
	}
}

func handleStopLog() {
	captureMu.Lock()
	defer captureMu.Unlock()
	if capture == nil {
		return
	}
	capture.stopped.Store(true)
	observeDNS(nil, "", 0)
	tunnel.SetTCPDiagnosticHook(nil)
	log.UnSubscribe(capture.logs)
	capture = nil
}

func (c *logCapture) duringWake(d tunnel.TCPDiagnostic) bool {
	start := c.wakeStart.Load()
	ms := d.Started.UnixMilli() - start
	return start > 0 && ms >= 0 && ms < 15000 && c.wakeEnabled.Load() && log.Level() != log.SILENT
}

func (c *logCapture) offer(d tunnel.TCPDiagnostic) {
	if c.stopped.Load() || (!includeTiming(d, log.Level()) && !c.duringWake(d)) {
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
		case row := <-c.dns:
			if !c.wakeEnabled.Load() || row.session != c.dnsSession.Load() {
				continue
			}
			event = row.event()
		case event = <-c.links:
			if !c.wakeEnabled.Load() {
				continue
			}
		case d := <-c.timings:
			if includeTiming(d, log.Level()) {
				event = timingEvent(d)
			} else if c.duringWake(d) {
				event = timingEvent(d)
				event.LogLevel = log.ERROR
				event.Payload = strings.Replace(event.Payload, "[TCP timing]", "[Wake TCP]", 1)
			} else {
				continue
			}
			if c.duringWake(d) {
				event.Payload += freshFields(d)
			}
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
	if v := d.Socket; v.Count > 0 {
		fmt.Fprintf(&s, " sockets=%d socket_kind=%s socket_result=%s budget_wait=%dms socket=%dms", v.Count, v.Kind, v.Result, v.Wait.Milliseconds(), v.Connect.Milliseconds())
		if !v.Started.IsZero() {
			fmt.Fprintf(&s, " socket_start=%dms", v.Started.Sub(d.Started).Milliseconds())
		}
		if !v.Connected.IsZero() && !d.DialEnd.Before(v.Connected) {
			fmt.Fprintf(&s, " after_connect=%dms", d.DialEnd.Sub(v.Connected).Milliseconds())
		}
		if v.HandshakeSeen {
			fmt.Fprintf(&s, " socks_handshake=%dms", v.Handshake.Milliseconds())
		}
	}
	if v := d.Socket; v.Redial != "" {
		fmt.Fprintf(&s, " redial=%s redial_start=%dms redial_decision=%dms", v.Redial, v.RedialStart.Sub(d.Started).Milliseconds(), v.RedialDecision.Milliseconds())
	}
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

// Append private wake metadata only inside the explicit MCP capture window.
func freshFields(d tunnel.TCPDiagnostic) string {
	var s strings.Builder
	v := d.Socket
	if v.WinnerPeer != 0 {
		fmt.Fprintf(&s, " winner_peer=%08x", v.WinnerPeer)
	}
	f := v.Fresh
	if f.Status != "" {
		fmt.Fprintf(&s, " fresh_status=%s fresh_stop=%s", f.Status, f.Stop)
		if f.Peer != 0 {
			fmt.Fprintf(&s, " fresh_peer=%08x", f.Peer)
		}
		if f.Status != "unobserved" {
			fmt.Fprintf(&s, " fresh_delay=%dus fresh_elapsed=%dus fresh_budget=%dus redial_decision=%dus", f.Delay.Microseconds(), f.Elapsed.Microseconds(), f.Budget.Microseconds(), v.RedialDecision.Microseconds())
		}
	}
	return s.String()
}
