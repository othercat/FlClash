package hotspot

import (
	"errors"
	"net"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"

	D "github.com/miekg/dns"
)

type testSharePlatform struct {
	links []link
	pf    map[string]*fakePlatform
}

func (s *testSharePlatform) detect(Environment) ([]link, error) { return s.links, nil }
func (s *testSharePlatform) forLink(l link) forwardingPlatform  { return s.pf[l.Interface] }

func TestSharedPathsRemainIndependent(t *testing.T) {
	// Local loopback permits two real DNS listeners on different ephemeral
	// ports without creating a privileged alias or changing host networking.
	wifi, wired := testLink(), testLink()
	wifi.Interface, wifi.DNSInterfaces = "bridge72", "ap3"
	wired.Interface, wired.DNSInterfaces = "bridge4", "en6"
	wpf, tpf := &fakePlatform{}, &fakePlatform{}
	shares := &testSharePlatform{[]link{wired, wifi}, map[string]*fakePlatform{wifi.Interface: wpf, wired.Interface: tpf}}
	m := testManager(wpf)
	m.platform = shares
	defer m.Close()
	status := m.SetEnabled(true)
	if !status.Active || status.Error != "" || status.Interface != wifi.Interface || len(status.Interfaces) != 2 {
		t.Fatalf("both shares and the Wi-Fi display address expected: %+v", status)
	}
	dns := m.paths[wifi.Interface].dns
	if dns.port == m.paths[wired.Interface].dns.port || wpf.installs != 1 || tpf.installs != 1 {
		t.Fatal("each share needs its own DNS listener and PF state")
	}
	shares.links = []link{wifi}
	tpf.removeErr = errors.New("busy")
	status = m.SetEnabled(true)
	if !status.Active || status.Error == "" || !m.dirty || m.paths[wifi.Interface].dns != dns || wpf.removes != 0 {
		t.Fatal("a failed Thunderbolt cleanup affected Wi-Fi or lost the retry")
	}
	tpf.removeErr = nil
	status = m.SetEnabled(true)
	if !status.Active || status.Error != "" || len(m.paths) != 1 || m.paths[wifi.Interface].dns != dns {
		t.Fatal("removing the other share restarted Wi-Fi")
	}
	// macOS can allocate a different bridge name after sharing is recreated.
	wired.Interface = "bridge17"
	shares.links = []link{wifi, wired}
	shares.pf[wired.Interface] = tpf
	tpf.installErr = errors.New("temporary load error")
	if s := m.SetEnabled(true); !s.Active || s.Error == "" || len(s.Interfaces) != 1 || wpf.removes != 0 {
		t.Fatal("one failing bridge disrupted a healthy one")
	}
	tpf.installErr = nil
	if s := m.SetEnabled(true); s.Error != "" || len(s.Interfaces) != 2 || m.paths[wifi.Interface].dns != dns {
		t.Fatal("replacement bridge did not recover independently")
	}
	m.Suspend()
	if m.Status().Active || !m.Status().Enabled || len(m.paths) != 0 {
		t.Fatal("suspend did not release both bridges and retain intent")
	}
	m.Resume()
	if s := m.Status(); !s.Active || len(s.Interfaces) != 2 {
		t.Fatal("did not restore both bridges")
	}
}

func TestSharedRulesFollowGatewayAddresses(t *testing.T) {
	wifi, wired := testLink(), testLink()
	wifi.Interface, wifi.DNSInterfaces = "bridge72", "ap3"
	wired.Interface, wired.DNSInterfaces = "bridge4", "en6"
	wired.Address, wired.Network = netip.MustParseAddr("192.168.77.9"), netip.MustParsePrefix("192.168.77.0/24")
	for _, gateway := range []string{"10.42.32.3/20", "172.22.88.129/27"} {
		prefix := netip.MustParsePrefix(gateway)
		wifi.Address, wifi.Network = prefix.Addr(), prefix.Masked()
		links, err := sharingNetworks([]link{wired, wifi})
		if err != nil {
			t.Fatal(err)
		}
		for i, l := range links {
			raw, err := rules(l, 12453)
			table, _, _ := strings.Cut(raw, "\n")
			if err != nil || !strings.Contains(table, links[1-i].Network.String()) ||
				!strings.Contains(raw, "-> "+l.Address.String()+" port 12453") ||
				!strings.Contains(raw, "on "+l.Interface+" route-to") ||
				!strings.Contains(raw, "from "+l.Network.String()+" to !") {
				t.Fatalf("gateway or local-subnet rules not derived from topology: %v\n%s", err, raw)
			}
		}
		if _, err := sharingNetworks([]link{wifi, wifi}); err == nil {
			t.Fatal("ambiguous duplicate bridge accepted")
		}
	}
}

func TestSharedSubnetHandoverWaitsForOldStates(t *testing.T) {
	old := testLink()
	next := old
	next.Interface = "bridge63"
	oldPF, newPF := &fakePlatform{}, &fakePlatform{}
	shares := &testSharePlatform{[]link{old}, map[string]*fakePlatform{old.Interface: oldPF, next.Interface: newPF}}
	m := testManager(oldPF)
	m.platform = shares
	defer m.Close()
	if s := m.SetEnabled(true); !s.Active {
		t.Fatal(s)
	}
	shares.links = []link{next}
	oldPF.removeErr = errors.New("busy")
	if s := m.SetEnabled(true); !s.Active || newPF.installs != 0 || !m.dirty {
		t.Fatal("an incoming bridge took a subnet whose former PF path is still attached")
	}
	oldPF.removeErr = nil
	if s := m.SetEnabled(true); s.Interface != next.Interface || s.Error != "" || newPF.installs != 1 {
		t.Fatal("bridge rename did not recover")
	}
	// Same interface and gateway, new DHCP prefix. Rebind DNS with the new
	// peer ACL and install the policy with the new source range.
	previous := m.paths[next.Interface].dns
	next.Network = netip.MustParsePrefix("127.0.0.0/28")
	shares.links = []link{next}
	if s := m.SetEnabled(true); s.Error != "" || s.Network != next.Network.String() ||
		m.paths[next.Interface].dns == previous || newPF.removes != 1 || newPF.installs != 2 {
		t.Fatal("new DHCP range was not applied")
	}
}

// Opt in on the affected Mac. PF only parses; small test DNS listeners use
// kernel-assigned high ports and never see the production DNS redirects.
func TestDarwinLiveSharingDiscoveryReadOnly(t *testing.T) {
	device := os.Getenv("FLCLASH_SHARE_CHECK_TUN")
	if device == "" {
		t.Skip("set an actual TUN interface to inspect the current Mac")
	}
	iface, err := net.InterfaceByName(device)
	if err != nil || !tunName.MatchString(device) {
		t.Fatal("expected an existing TUN interface")
	}
	addresses, err := iface.Addrs()
	if err != nil {
		t.Fatal(err)
	}
	env := Environment{TunDevice: device}
	for _, a := range addresses {
		if prefix, err := netip.ParsePrefix(a.String()); err == nil && prefix.Addr().Is4() {
			env.TunAddress = prefix.Addr()
			break
		}
	}
	p := newPlatform().(*darwinPlatform)
	links, err := p.sharedLinks(env)
	if err != nil {
		t.Fatal(err)
	}
	for _, l := range links {
		raw, err := rules(l, 12453)
		if err != nil {
			t.Fatal(err)
		}
		child := p.forLink(l).(*darwinPlatform)
		if _, err := command(raw, "/sbin/pfctl", "-n", "-a", child.anchor, "-f", "-"); err != nil {
			t.Fatal(err)
		}
		t.Run(l.Interface, func(t *testing.T) {
			testShareDNS(t, l)
			t.Logf("interface=%s members=%s gateway=%s subnet=%s PF syntax OK, TCP and UDP DNS OK", l.Interface, l.DNSInterfaces, l.Address, l.Network)
		})
	}
}

func testShareDNS(t *testing.T, l link) {
	t.Helper()
	const name = "share-probe.invalid."
	listener, err := listenDNS(l, D.HandlerFunc(func(w D.ResponseWriter, request *D.Msg) {
		reply := new(D.Msg)
		reply.SetReply(request)
		reply.Rcode = D.RcodeRefused
		if len(request.Question) == 1 && request.Question[0].Name == name {
			reply.Rcode = D.RcodeSuccess
			reply.Answer = []D.RR{&D.A{Hdr: D.RR_Header{Name: name, Rrtype: D.TypeA, Class: D.ClassINET}, A: net.IPv4(192, 0, 2, 1)}}
		}
		_ = w.WriteMsg(reply)
	}))
	if err != nil {
		t.Fatal(err)
	}
	defer listener.close()
	ip := net.IP(l.Address.AsSlice())
	for _, network := range []string{"tcp4", "udp4"} {
		var local net.Addr = &net.UDPAddr{IP: ip}
		if network == "tcp4" {
			local = &net.TCPAddr{IP: ip}
		}
		client := D.Client{Net: network, Timeout: 2 * time.Second, Dialer: &net.Dialer{LocalAddr: local, Timeout: 2 * time.Second}}
		q := new(D.Msg)
		q.SetQuestion(name, D.TypeA)
		reply, _, err := client.Exchange(q, net.JoinHostPort(ip.String(), stringPort(listener.port)))
		if err != nil || reply.Rcode != D.RcodeSuccess || len(reply.Answer) != 1 {
			t.Fatalf("%s DNS on %s: %v, %v", network, l.Interface, reply, err)
		}
	}
}
