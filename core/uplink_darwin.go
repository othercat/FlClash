package main

import (
	"context"
	"net"
	"os/exec"
	"strings"
	"time"

	"core/hotspot"

	"github.com/metacubex/mihomo/component/uplink"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/log"
)

// The listener lifecycle is serialized by runLock. Network notifications
// only wake the monitor. Never read routes or launch tools in a TUN callback.
var (
	uplinkChanged = make(chan struct{}, 1)
	uplinkCancel  context.CancelFunc
	uplinkDone    chan struct{}
)

func init() {
	sing_tun.DefaultInterfaceChanged = func() {
		select {
		case uplinkChanged <- struct{}{}:
		default:
		}
	}
}

type uplinkSource struct {
	name, address string
}

func nativeUplink() uplinkSource {
	name, err := hotspot.DefaultRouteInterface()
	if err != nil || !strings.HasPrefix(name, "en") && !strings.HasPrefix(name, "pdp_ip") {
		return uplinkSource{}
	}
	iface, err := net.InterfaceByName(name)
	if err != nil || iface.Flags&net.FlagUp == 0 {
		return uplinkSource{}
	}
	addrs, _ := iface.Addrs()
	for _, addr := range addrs {
		if n, ok := addr.(*net.IPNet); ok && n.IP.To4() != nil && n.IP.IsGlobalUnicast() {
			return uplinkSource{name, n.String()}
		}
	}
	return uplinkSource{}
}

// Match the hardware port, never a user-edited service name, its priority,
// an attached-but-idle phone, the SSID or an assumed 172.20.10.x subnet.
func hardwarePort(services, name string) string {
	for _, row := range strings.Split(services, "\n") {
		row = strings.TrimSpace(row)
		if !strings.HasPrefix(row, "(Hardware Port: ") {
			continue
		}
		port, device, ok := strings.Cut(strings.TrimPrefix(row, "(Hardware Port: "), ", Device: ")
		if ok && device == name+")" {
			return strings.ToLower(strings.TrimSpace(port))
		}
	}
	return ""
}

func cellularPort(port string) bool {
	switch strings.TrimRight(port, " 0123456789") {
	case "iphone usb", "ipad usb", "android usb", "usb tethering", "android usb tethering", "cellular", "mobile broadband":
		return true
	}
	return strings.HasSuffix(port, " mobile broadband") || strings.HasSuffix(port, " usb tethering")
}

func expensiveWiFi(flags string) bool {
	for _, line := range strings.Split(flags, "\n") {
		line = strings.TrimSpace(line)
		if !strings.HasPrefix(line, "eflags=") {
			continue
		}
		_, values, ok := strings.Cut(line, "<")
		if ok {
			for _, value := range strings.Split(strings.TrimSuffix(values, ">"), ",") {
				if strings.TrimSpace(value) == "EXPENSIVE" {
					return true
				}
			}
		}
	}
	return false
}

type uplinkMonitor struct {
	source  uplinkSource
	mobile  string
	retryAt time.Time
	read    func(context.Context, string, ...string) (string, error)
}

func readLinkInfo(ctx context.Context, file string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, file, args...)
	cmd.Env = []string{"LC_ALL=C", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"}
	out, err := cmd.Output()
	return string(out), err
}

func (m *uplinkMonitor) classify(ctx context.Context, name string) (bool, bool) {
	if strings.HasPrefix(name, "pdp_ip") {
		return true, true
	}
	if !strings.HasPrefix(name, "en") {
		return false, true
	}
	ctx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	services, err := m.read(ctx, "/usr/sbin/networksetup", "-listnetworkserviceorder")
	if err != nil {
		return false, false
	}
	port := hardwarePort(services, name)
	if port == "wi-fi" || port == "airport" {
		flags, err := m.read(ctx, "/sbin/ifconfig", "-v", name)
		return err == nil && expensiveWiFi(flags), err == nil
	}
	return cellularPort(port), port != ""
}

func (m *uplinkMonitor) refresh(ctx context.Context, src uplinkSource) {
	if src == m.source && (m.retryAt.IsZero() || time.Now().Before(m.retryAt)) {
		return
	}
	mobile, ok := m.classify(ctx, src.name)
	if ctx.Err() != nil {
		return
	}
	m.source = src
	m.retryAt = time.Time{}
	if !ok {
		// Do not keep spawning commands on an unknown adapter.
		m.retryAt = time.Now().Add(30 * time.Second)
	}
	name := ""
	if mobile {
		name = src.name
	}
	if m.mobile != name {
		m.mobile = name
		uplink.SetCellular(name)
		if name == "" {
			log.Infoln("[Uplink] cellular protection off")
		} else {
			log.Infoln("[Uplink] cellular protection on for %s", name)
		}
	}
}

func startUplinkMonitor() {
	if uplinkCancel != nil {
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	uplinkCancel = cancel
	done := make(chan struct{})
	uplinkDone = done
	m := uplinkMonitor{read: readLinkInfo}
	// Establish the budget before resuming the first automatic group.
	m.refresh(ctx, nativeUplink())
	go func() {
		defer close(done)
		// Fallback for proxy-only mode and missed notifications. The steady
		// path is a native read. No subprocess is spawned on a stable link.
		ticker := time.NewTicker(10 * time.Second)
		defer ticker.Stop()
		var cpu cpuSample
		cpu.sample()
		for {
			select {
			case <-ctx.Done():
				return
			case <-uplinkChanged:
			case <-ticker.C:
				cpu.sample()
			}
			m.refresh(ctx, nativeUplink())
		}
	}()
}

func stopUplinkMonitor() {
	if uplinkCancel == nil {
		return
	}
	uplinkCancel()
	<-uplinkDone
	uplinkCancel, uplinkDone = nil, nil
	uplink.SetCellular("")
}
