package main

import (
	"fmt"
	"runtime"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/log"
)

// A power transition changes the phase, never the identity of a capture.
type dnsSession struct {
	phase atomic.Value // string
	drops atomic.Uint64
}

type dnsEvent struct {
	phase   string
	session *dnsSession
	row     resolver.WakeDNSRecord
	drops   uint64
}

func (e dnsEvent) event() log.Event {
	r := e.row
	end := ""
	if !r.Ended.IsZero() {
		end = " " + r.Ended.UTC().Format("15:04:05.000000Z")
	}
	if r.NodeRef != 0 {
		end += fmt.Sprintf(" node=%d at=%d", r.NodeRef, r.CaptureUS)
		for _, ref := range r.ChainRefs {
			if ref == 0 {
				break
			}
			end += fmt.Sprintf("/%d", ref)
		}
	}
	return log.Event{LogLevel: log.ERROR, Payload: fmt.Sprintf(
		"[Wake DNS] %s %s %d %s %s %s %s %s %s %s %d %d %d %d %d %d %t %d%s",
		r.Started.UTC().Format("15:04:05.000Z"), e.phase, r.ID, r.Target, r.QType, r.Path, r.Step, r.Source, r.Cache, r.Failure, r.ElapsedUS, r.RemainingMS, r.RCode, r.Addresses, r.Aliases, r.TTL, r.Truncated, e.drops, end)}
}

// Called under captureMu. Keep the same alias map and sequence across
// sleep and wake. Only expiry or stopping a capture retires its callbacks.
func observeDNS(c *logCapture, phase string, epoch int64) {
	if runtime.GOOS != "darwin" {
		return
	}
	if c == nil || !c.wakeEnabled.Load() {
		if c != nil {
			c.dnsSession.Store(nil)
		}
		resolver.SetWakeDNSHook(nil)
		return
	}
	session := c.dnsSession.Load()
	if session == nil {
		session = new(dnsSession)
		session.phase.Store(phase)
		c.dnsSession.Store(session)
		resolver.SetWakeDNSHook(func(row resolver.WakeDNSRecord) {
			if c.stopped.Load() || !c.wakeEnabled.Load() || c.dnsSession.Load() != session || log.Level() == log.SILENT {
				return
			}
			select {
			case c.dns <- dnsEvent{phase: session.phase.Load().(string), session: session, row: row, drops: session.drops.Load()}:
			default:
				session.drops.Add(1)
			}
		})
	} else {
		session.phase.Store(phase)
	}
	if phase == "wake" {
		time.AfterFunc(55*time.Second, func() {
			captureMu.Lock()
			defer captureMu.Unlock()
			if capture == c && c.wakeEpoch.Load() == epoch && c.dnsSession.Load() == session {
				resolver.SetWakeDNSHook(nil)
				c.dnsSession.Store(nil)
			}
		})
	}
}
