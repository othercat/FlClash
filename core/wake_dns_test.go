package main

import (
	"context"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	D "github.com/miekg/dns"
)

func TestWakeDNSWire(t *testing.T) {
	at := time.Date(2026, 12, 31, 23, 59, 55, 1000000, time.UTC)
	d := dnsEvent{phase: "wake", row: resolver.WakeDNSRecord{Started: at, ID: 7, Target: "apple", QType: "a", Path: "tun_udp", Step: "sent", Source: "raw", Cache: "stale", Failure: "none", ElapsedUS: 202, RemainingMS: -1200, Aliases: 1, TTL: 30}}
	if d.event().Payload != "[Wake DNS] 23:59:55.001Z wake 7 apple a tun_udp sent raw stale none 202 -1200 0 0 1 30 false 0" {
		t.Fatal("wire format changed")
	}
}

func TestWakeDNSDropAndRetire(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip()
	}
	c := &logCapture{dns: make(chan dnsEvent, 1)}
	c.wakeEnabled.Store(true)
	c.wakeEpoch.Store(1)
	observeDNS(c, "armed", 1)
	defer observeDNS(nil, "", 0)
	q := new(D.Msg).SetQuestion("www.apple.com.", D.TypeA)
	_, v := resolver.BeginWakeDNS(context.Background(), q, "tun_udp")
	v.Finish("sent", nil, nil)
	if len(c.dns) != 1 {
		t.Fatal("capture missing")
	}
	<-c.dns
	v.Finish("sent", nil, nil)
	if (<-c.dns).drops != 1 {
		t.Fatal("drop not counted")
	}
	c.wakeEpoch.Store(2)
	observeDNS(c, "sleep", 2)
	a := new(D.Msg).SetReply(q)
	a.Answer = []D.RR{&D.CNAME{Hdr: D.RR_Header{Name: q.Question[0].Name, Rrtype: D.TypeCNAME}, Target: "private.invalid."}}
	v.Finish("sent", a, nil)
	if x := <-c.dns; x.phase != "sleep" || x.row.ID != 1 || x.row.Ended.IsZero() {
		t.Fatal("lost cross-phase answer")
	}
	_, alias := resolver.BeginWakeDNS(context.Background(), new(D.Msg).SetQuestion("private.invalid.", D.TypeA), "tun_udp")
	if alias == nil || (<-c.dns).row.ID != 2 {
		t.Fatal("alias not retained")
	}
	c.wakeEpoch.Store(3)
	observeDNS(c, "wake", 3)
	alias.Written(nil, context.DeadlineExceeded, nil)
	if x := <-c.dns; x.phase != "wake" || x.row.ID != 2 || x.row.Target != "apple_alias" || x.row.Failure != "timeout" {
		t.Fatal("lost in-flight alias write")
	}
	c.wakeEnabled.Store(false)
	observeDNS(c, "armed", 4)
	c.wakeEnabled.Store(true)
	observeDNS(c, "armed", 5)
	alias.Finish("sent", nil, nil)
	if len(c.dns) != 0 {
		t.Fatal("stale callback")
	}
}

func TestWakeDNSAliasReferences(t *testing.T) {
	var rows []resolver.WakeDNSRecord
	resolver.SetWakeDNSHook(func(r resolver.WakeDNSRecord) { rows = append(rows, r) })
	defer resolver.SetWakeDNSHook(nil)
	begin := func(name string) *resolver.WakeDNSQuery {
		_, q := resolver.BeginWakeDNS(context.Background(), new(D.Msg).SetQuestion(name, D.TypeA), "tun_udp")
		return q
	}
	alias := func(name, target string) D.RR {
		return &D.CNAME{Hdr: D.RR_Header{Name: name, Rrtype: D.TypeCNAME, Class: D.ClassINET}, Target: target}
	}
	root := begin("www.apple.com.")
	root.Written(&D.Msg{Answer: []D.RR{
		alias("other.invalid.", "never.invalid."),
		alias("www.apple.com.", "One.invalid."),
		alias("one.INVALID.", "two.invalid."),
	}}, nil, nil)
	if begin("never.invalid.") != nil || len(rows) != 2 {
		t.Fatal("unrelated alias")
	}
	a, b := rows[1].ChainRefs[0], rows[1].ChainRefs[1]
	if a == 0 || b == 0 || a == b || rows[1].NodeRef != 1 {
		t.Fatal("indistinct chain")
	}
	q := begin("TWO.invalid.")
	q.Written(&D.Msg{MsgHdr: D.MsgHdr{Rcode: D.RcodeServerFailure}}, context.DeadlineExceeded, nil)
	begin("One.invalid.")
	if rows[2].NodeRef != b || rows[3].NodeRef != b || rows[4].NodeRef != a || rows[3].RCode != 2 || rows[3].CaptureUS < rows[2].CaptureUS {
		t.Fatal("alias write lost")
	}
	rows[1].CaptureUS = 500
	m := (dnsEvent{phase: "sleep", row: rows[1]}).event().Payload
	if !strings.HasSuffix(m, " node=1 at=500/3/4") || strings.Contains(m, "invalid") {
		t.Fatal("unsafe wire")
	}
	resolver.SetWakeDNSHook(func(resolver.WakeDNSRecord) {})
	if begin("Two.invalid.") != nil {
		t.Fatal("learned names outlived capture")
	}
}
