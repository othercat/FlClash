package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
)

func TestTimingLevels(t *testing.T) {
	normal := tunnel.TCPDiagnostic{Outcome: "reply", ResolveResult: "ok", Attempts: 1, FirstUpload: time.Second, FirstReply: time.Second + time.Millisecond}
	if includeTiming(normal, log.ERROR) || !includeTiming(normal, log.INFO) {
		t.Fatal("normal traffic at error level")
	}
	for name, change := range map[string]func(*tunnel.TCPDiagnostic){
		"retry":       func(d *tunnel.TCPDiagnostic) { d.Attempts = 2 },
		"dial":        func(d *tunnel.TCPDiagnostic) { d.Outcome = "dial_failed"; d.Failure = "timeout" },
		"late DNS":    func(d *tunnel.TCPDiagnostic) { d.ResolveResult = "timeout" },
		"no reply":    func(d *tunnel.TCPDiagnostic) { d.Outcome = "no_reply" },
		"setup":       func(d *tunnel.TCPDiagnostic) { d.Setup = slowTCP },
		"first reply": func(d *tunnel.TCPDiagnostic) { d.FirstReply = d.FirstUpload + slowTCP },
	} {
		d := normal
		change(&d)
		if !includeTiming(d, log.ERROR) || includeTiming(d, log.SILENT) {
			t.Errorf("incorrect level for %s", name)
		}
	}
	normal.FirstUpload, normal.FirstReply = time.Minute, time.Minute+time.Millisecond
	if includeTiming(normal, log.ERROR) {
		t.Fatal("counted client idle time as outbound delay")
	}
	normal.Outcome = "rejected"
	if includeTiming(normal, log.ERROR) {
		t.Fatal("policy rejection shown as network failure")
	}
}

func TestTimingLogWire(t *testing.T) {
	d := tunnel.TCPDiagnostic{Request: "0123abcd-1234-4567-89ab-0123456789ab", Rule: "Domain", Outcome: "reply", ResolveResult: "ok", Cache: "hit", DialCache: "miss", Attempts: 2,
		Dial: 2200 * time.Millisecond, DialDNS: time.Second, Setup: 2400 * time.Millisecond, FirstUpload: time.Millisecond, FirstReply: 89 * time.Millisecond, Total: 2489 * time.Millisecond}
	e := timingEvent(d)
	b, err := json.Marshal(Message{Type: LogMessage, Data: e})
	if err != nil || e.LogLevel != log.ERROR {
		t.Fatal(err)
	}
	for _, key := range []string{"[TCP timing]", "#0123abcd", "dns=0ms(ok,hit)", "dial=2200ms(incl_dns=1000ms,miss)", "attempts=2", "reply_wait=88ms", "total=2489ms", `"LogLevel":"error"`} {
		if !strings.Contains(string(b), key) {
			t.Errorf("missing %q", key)
		}
	}
	if strings.Contains(string(b), d.Request) {
		t.Fatal("full request ID in log")
	}
}

func TestTimingCaptureBounded(t *testing.T) {
	initial := log.Level()
	defer log.SetLevel(initial)
	log.SetLevel(log.ERROR)
	c := logCapture{timings: make(chan tunnel.TCPDiagnostic, 1)}
	d := tunnel.TCPDiagnostic{Outcome: "dial_failed", Failure: "timeout"}
	c.offer(d)
	c.offer(d)
	if len(c.timings) != 1 {
		t.Fatal("unexpected queue size")
	}
	<-c.timings
	c.stopped.Store(true)
	c.offer(d)
	if len(c.timings) != 0 {
		t.Fatal("accepted timing after stop")
	}
}
