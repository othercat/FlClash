package main

import (
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/tunnel"
)

func TestWakeTimingPrivacyAndWindow(t *testing.T) {
	at := time.Date(2026, 12, 31, 11, 22, 33, 444000000, time.UTC)
	sample := linkSample{device: "private-name", route: true, up: true, running: true, ipv4: true, media: "active"}
	got := sample.event("wake", at, 101, false).Payload
	if got != "[Wake timing] 11:22:33.444Z wake elapsed=101ms route=true up=true running=true ipv4=true media=active changed=false" {
		t.Fatal("unexpected marker")
	}
	c := new(logCapture)
	c.wakeStart.Store(at.UnixMilli())
	d := tunnel.TCPDiagnostic{Started: at, Outcome: "reply", Attempts: 1, FirstUpload: -1, FirstReply: -1, DialEnd: at.Add(39 * time.Millisecond),
		Socket: dialer.SocketTiming{Count: 1, Kind: "external", Result: "connected", Started: at.Add(2 * time.Millisecond), Connected: at.Add(35 * time.Millisecond), Wait: time.Millisecond, Connect: 33 * time.Millisecond, HandshakeSeen: true, Handshake: 3 * time.Millisecond}}
	if c.duringWake(d) {
		t.Fatal("wake diagnostics without request")
	}
	c.wakeEnabled.Store(true)
	if !c.duringWake(d) {
		t.Fatal("wake not active")
	}
	if !strings.Contains(timingEvent(d).Payload, "sockets=1 socket_kind=external socket_result=connected budget_wait=1ms socket=33ms socket_start=2ms after_connect=4ms socks_handshake=3ms") {
		t.Fatal("missing phases")
	}
	d.Started = at.Add(15 * time.Second)
	if c.duringWake(d) {
		t.Fatal("wake window exceeded")
	}
	d.Started = at.Add(-time.Second)
	if c.duringWake(d) {
		t.Fatal("record from before wake")
	}
}

func TestWakeLinkRequiresSameLiveRoute(t *testing.T) {
	down := linkSample{device: "en-test", route: true, up: true, running: true, ipv4: true, media: "inactive"}
	up := down
	up.media = "active"
	var valid linkTransition
	if arm, fire := valid.update(down); !arm || fire {
		t.Fatal("no arm")
	}
	if arm, fire := valid.update(down); arm || fire {
		t.Fatal("duplicate arm")
	}
	if arm, fire := valid.update(up); arm || !fire {
		t.Fatal("missed recovery")
	}
	if arm, fire := valid.update(up); arm || fire {
		t.Fatal("fired twice")
	}
	for _, change := range []func(*linkSample){
		func(s *linkSample) { s.device = "en-other" }, func(s *linkSample) { s.route = false },
		func(s *linkSample) { s.up = false }, func(s *linkSample) { s.running = false },
		func(s *linkSample) { s.ipv4 = false }, func(s *linkSample) { s.media = "unknown" },
	} {
		var edge linkTransition
		edge.update(down)
		invalid := up
		change(&invalid)
		if _, fire := edge.update(invalid); fire {
			t.Fatal("unsafe transition")
		}
		if _, fire := edge.update(up); fire {
			t.Fatal("recovered stale identity")
		}
	}
	var alreadyUp linkTransition
	if arm, fire := alreadyUp.update(up); arm || fire || !alreadyUp.done {
		t.Fatal("link already live")
	}
}

func TestWakeRecoveryTimingFields(t *testing.T) {
	now := time.Now()
	d := tunnel.TCPDiagnostic{Started: now, Socket: dialer.SocketTiming{Count: 1, Redial: "won", RedialStart: now.Add(time.Second), RedialDecision: 12 * time.Millisecond}}
	if !strings.Contains(timingEvent(d).Payload, "redial=won redial_start=1000ms redial_decision=12ms") {
		t.Fatal("missing redial metrics")
	}
}

func TestWakeFreshWire(t *testing.T) {
	d := tunnel.TCPDiagnostic{Socket: dialer.SocketTiming{WinnerPeer: 10, RedialDecision: time.Millisecond, Fresh: dialer.RedialDetail{
		Peer: 11, Status: "canceled", Stop: "race_end", Delay: 200 * time.Microsecond, Elapsed: 803 * time.Microsecond, Budget: time.Second}}}
	if freshFields(d) != " winner_peer=0000000a fresh_status=canceled fresh_stop=race_end fresh_peer=0000000b fresh_delay=200us fresh_elapsed=803us fresh_budget=1000000us redial_decision=1000us" {
		t.Fatal("incomplete fresh wire")
	}
	if freshFields(tunnel.TCPDiagnostic{}) != "" {
		t.Fatal("absent fields")
	}
}
