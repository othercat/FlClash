package main

import (
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/tunnel"
	"testing"
)

func TestSelectedProbePathFollowsSelectionAndMode(t *testing.T) {
	old := config.GetProxyNameList()
	t.Cleanup(func() { config.SetProxyNameList(old) })
	cfg, err := config.Parse([]byte(`proxies:
  - {name: leaf, type: socks5, server: 127.0.0.1, port: 1}
proxy-groups:
  - {name: primary, type: select, proxies: [other, SY_JP]}
  - {name: other, type: url-test, proxies: [leaf], url: "http://fixture.invalid", interval: 60}
  - {name: SY_JP, type: url-test, proxies: [leaf], url: "https://fixture.invalid", interval: 60}
rules: ["MATCH,primary"]
`))
	if err != nil {
		t.Fatal(err)
	}
	order := config.GetProxyNameList()
	main := cfg.Proxies["primary"].Adapter().(outboundgroup.SelectAble)
	main.ForceSet("SY_JP")
	path := selectedProbePath(tunnel.Rule, order, cfg.Proxies)
	if path["primary"] != "SY_JP" || path["SY_JP"] != "leaf" || len(path) != 2 {
		t.Fatal(path)
	}
	main.ForceSet("other")
	path = selectedProbePath(tunnel.Rule, order, cfg.Proxies)
	if path["primary"] != "other" || path["other"] != "leaf" || len(path) != 2 {
		t.Fatal(path)
	}
	global := cfg.Proxies["GLOBAL"].Adapter().(outboundgroup.SelectAble)
	global.ForceSet("SY_JP")
	path = selectedProbePath(tunnel.Global, order, cfg.Proxies)
	if path["SY_JP"] != "leaf" || path["other"] != "" {
		t.Fatal(path)
	}
	if len(selectedProbePath(tunnel.Direct, order, cfg.Proxies)) != 0 {
		t.Fatal("direct mode woke a lazy group")
	}
}
