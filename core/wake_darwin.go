package main

import (
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"strings"
	"time"
	"unsafe"

	"core/hotspot"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/log"
	"golang.org/x/sys/unix"
)

func init() { dns.EnableWakeAliases() }

// Passive only. Query Darwin media state, separate from admin UP/RUNNING.
// ifmediareq uses 4-byte packing on Darwin, status follows two int fields.
func mediaState(name string) string {
	fd, err := unix.Socket(unix.AF_INET, unix.SOCK_DGRAM, 0)
	if err != nil {
		return "unknown"
	}
	defer unix.Close(fd)
	var req [44]byte
	if len(name) >= unix.IFNAMSIZ || (unix.SIOCGIFMEDIA>>16)&0x1fff != len(req) {
		return "unknown"
	}
	copy(req[:], name)
	_, _, errno := unix.Syscall(unix.SYS_IOCTL, uintptr(fd), unix.SIOCGIFMEDIA, uintptr(unsafe.Pointer(&req[0])))
	status := binary.NativeEndian.Uint32(req[24:28])
	if errno != 0 || status&1 == 0 {
		return "unknown"
	}
	if status&2 != 0 {
		return "active"
	}
	return "inactive"
}

type linkSample struct {
	device                   string
	route, up, running, ipv4 bool
	media                    string
}

func readLink(previous string) linkSample {
	name, err := hotspot.DefaultRouteInterface()
	s := linkSample{device: previous, media: "unknown"}
	if err == nil && strings.HasPrefix(name, "en") {
		s.device = name
		s.route = true
	}
	if s.device == "" {
		return s
	}
	iface, err := net.InterfaceByName(s.device)
	if err != nil {
		return s
	}
	s.up = iface.Flags&net.FlagUp != 0
	s.running = iface.Flags&net.FlagRunning != 0
	s.media = mediaState(s.device)
	addrs, _ := iface.Addrs()
	for _, addr := range addrs {
		if addr, ok := addr.(*net.IPNet); ok && addr.IP.To4() != nil && addr.IP.IsGlobalUnicast() {
			s.ipv4 = true
			break
		}
	}
	return s
}

func (s linkSample) event(phase string, at time.Time, elapsed int64, changed bool) log.Event {
	return log.Event{LogLevel: log.ERROR, Payload: fmt.Sprintf("[Wake timing] %s %s elapsed=%dms route=%t up=%t running=%t ipv4=%t media=%s changed=%t", at.UTC().Format("15:04:05.000Z"), phase, elapsed, s.route, s.up, s.running, s.ipv4, s.media, changed)}
}

// Serialized by captureMu. Capture only controls reporting. A later sleep
// invalidates the previous generation even when diagnostics are switched off.
var stopWakeMonitor func()

func startLinkMonitor(c *logCapture, phase string, epoch int64) {
	if phase == "sleep" || phase == "wake" {
		dns.SetAliasSleep(phase == "sleep")
	}
	if phase != "armed" && stopWakeMonitor != nil {
		stopWakeMonitor()
		stopWakeMonitor = nil
	}
	if phase != "wake" {
		if c != nil {
			go monitorLink(context.Background(), nil, nil, c, phase, epoch)
		}
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	w := dialer.NewWakeWindow()
	a := dns.NewAliasWindow()
	stopWakeMonitor = func() { cancel(); w.Stop(); a.Stop() }
	go monitorLink(ctx, w, a, c, phase, epoch)
}

type linkTransition struct {
	device string
	done   bool
}

// Require a confirmed down-to-up edge on the same physical route. Fail
// closed on lost identity, an initially live link or ambiguous media.
func (t *linkTransition) update(s linkSample) (arm, recoverLink bool) {
	if t.done {
		return
	}
	if !s.route || s.device == "" || (t.device != "" && t.device != s.device) || s.media == "unknown" {
		t.done = true
		return
	}
	if s.media == "inactive" {
		if t.device == "" {
			t.device = s.device
			arm = true
		}
		return
	}
	t.done = true
	return false, t.device != "" && s.media == "active" && s.up && s.running && s.ipv4
}

func monitorLink(ctx context.Context, w *dialer.WakeWindow, a *dns.AliasWindow, c *logCapture, phase string, epoch int64) {
	start := time.Now()
	var last linkSample
	var reported time.Time
	var transition linkTransition
	if w != nil {
		defer w.Stop()
		defer a.Stop()
	}
	capturing := func() bool {
		return c != nil && !c.stopped.Load() && c.wakeEnabled.Load() && c.wakeEpoch.Load() == epoch
	}
	for {
		if ctx.Err() != nil || (w == nil && !capturing()) {
			return
		}
		sample := readLink(last.device)
		now := time.Now()
		elapsed := now.Sub(start)
		if w != nil && !transition.done {
			arm, up := transition.update(sample)
			switch {
			case elapsed >= 10*time.Second:
				transition.done = true
				w.Stop()
				a.Stop()
			case arm:
				w.Arm(sample.device)
				a.Arm()
			case up:
				w.Recover()
				a.Recover()
			case transition.done:
				w.Stop()
				a.Stop()
			}
		}
		if capturing() && (reported.IsZero() || sample != last || now.Sub(reported) >= time.Second || elapsed >= 15*time.Second) {
			changed := last.device != "" && last.device != sample.device
			select {
			case c.links <- sample.event(phase, now, elapsed.Milliseconds(), changed):
			default:
			}
			reported = now
		}
		last = sample
		if phase != "wake" || elapsed >= 15*time.Second {
			return
		}
		if transition.done && !capturing() {
			// Allow an already issued one-second connect to finish without polling.
			select {
			case <-ctx.Done():
			case <-time.After(time.Second):
			}
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(100 * time.Millisecond):
		}
	}
}
