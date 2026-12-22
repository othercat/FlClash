package main

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/uplink"
)

const serviceFixture = `(1) iPhone USB 2
(Hardware Port: iPhone USB, Device: en28)
(2) iPhone USB
(Hardware Port: Wi-Fi, Device: en0)
(3) Thunderbolt Bridge
(Hardware Port: Thunderbolt Bridge, Device: bridge0)
(4) modem
(Hardware Port: ZTE Mobile Broadband, Device: en21)
(5) USB
(Hardware Port: Lenovo USB-C to LAN, Device: en15)
(6) My Phone
(Hardware Port: iPad USB, Device: en97)
(7) Tether
(Hardware Port: Android USB Tethering, Device: en29)`

func TestUplinkFollowsHardwareAndActivePathOnly(t *testing.T) {
	defer uplink.SetCellular("")
	var reads int
	var expensive, fail bool
	m := uplinkMonitor{read: func(_ context.Context, file string, args ...string) (string, error) {
		reads++
		if fail {
			return "", errors.New("service is not ready")
		}
		switch file {
		case "/usr/sbin/networksetup":
			if len(args) != 1 || args[0] != "-listnetworkserviceorder" {
				t.Fatal(args)
			}
			return serviceFixture, nil
		case "/sbin/ifconfig":
			if len(args) != 2 || args[0] != "-v" || args[1] != "en0" {
				t.Fatal(args)
			}
			if expensive {
				return "  eflags=4020<EXPENSIVE,AUTOCONFIGURING>", nil
			}
			return "xflags=200<CONSTRAINED>\neflags=0<EXPENSIVE_OTHER>", nil
		default:
			t.Fatal("unexpected executable", file)
			return "", nil
		}
	}}
	ctx := context.Background()
	check := func(name, ip string, want bool) {
		t.Helper()
		src := uplinkSource{name, ip}
		m.refresh(ctx, src)
		if (uplink.Current() != nil) != want {
			t.Fatal(name, want)
		}
		if !fail {
			n := reads
			for i := 0; i < 50; i++ {
				m.refresh(ctx, src)
			}
			if reads != n {
				t.Fatalf("repeated commands on stable %s", name)
			}
		}
	}
	check("en0", "10.1.1.8/16", false)
	check("en28", "192.168.55.3/24", true)
	check("bridge0", "192.168.2.1/24", false)
	check("en21", "192.168.0.221/24", true)
	check("en15", "172.20.10.3/28", false)
	check("en97", "10.22.0.3/24", true)
	check("en29", "10.22.0.3/24", true)
	check("utun4", "198.19.0.1/30", false)
	check("pdp_ip0", "100.66.1.5/24", true)
	check("en0", "10.1.1.8/16", false)
	expensive = true
	check("en0", "172.20.10.2/28", true)
	expensive = false
	check("en0", "10.1.1.8/16", false)
	fail = true
	check("en28", "172.20.10.3/28", false)
	before := reads
	check("en28", "172.20.10.3/28", false)
	if reads != before {
		t.Fatal("failed classification triggered repeated commands")
	}
	m.retryAt = m.retryAt.Add(-time.Minute)
	fail = false
	check("en28", "172.20.10.3/28", true)
	check("", "", false)
}

func TestUplinkReadOnlyNativeClassification(t *testing.T) {
	src := nativeUplink()
	if src.name == "" {
		t.Skip("no physical IPv4 default")
	}
	m := uplinkMonitor{read: readLinkInfo}
	mobile, ok := m.classify(context.Background(), src.name)
	if !ok {
		t.Skip("hardware port unavailable")
	}
	t.Logf("physical interface=%s mobile=%t", src.name, mobile)
}

func TestUplinkListenerIdempotentStop(t *testing.T) {
	defer stopUplinkMonitor()
	startUplinkMonitor()
	done := uplinkDone
	startUplinkMonitor()
	if done == nil || done != uplinkDone {
		t.Fatal("duplicate monitor")
	}
	stopUplinkMonitor()
	stopUplinkMonitor()
	if uplink.Current() != nil || uplinkDone != nil {
		t.Fatal("monitor left state behind")
	}
}
