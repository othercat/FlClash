package main

import (
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/adapter/provider"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

// Protected by runLock, like the listener and currentConfig. Selection is
// followed only after patchSelectGroup, never forced or inferred from a name.
func pauseProbes() {
	if currentConfig != nil {
		provider.PauseHealthChecks(currentConfig.Providers)
	}
}

func resumeProbes() {
	if !isRunning || currentConfig == nil || power.phase == sleeping || power.phase == settling {
		return
	}
	selected := selectedProbePath(currentConfig.General.Mode, config.GetProxyNameList(), tunnel.AllProxies())
	if power.phase == selectedOnly {
		resumeSelected(currentConfig.Providers, selected)
		return
	}
	provider.ResumeHealthChecks(currentConfig.Providers, selected)
}

func selectedProbePath(mode tunnel.TunnelMode, order []string, proxies map[string]C.Proxy) map[string]string {
	path := make(map[string]string)
	var name string
	switch mode {
	case tunnel.Global:
		name = "GLOBAL"
	case tunnel.Rule:
		// FlClash shows the first configured group as the main rule-mode
		// selector. Rule-specific groups wake on first real use.
		for _, n := range order {
			if p := proxies[n]; n != "GLOBAL" && p != nil {
				if _, ok := p.Adapter().(outboundgroup.ProxyGroup); ok {
					name = n
					break
				}
			}
		}
	}
	seen := map[string]bool{}
	for name != "" && !seen[name] {
		seen[name] = true
		p := proxies[name]
		if p == nil {
			break
		}
		group, ok := p.Adapter().(outboundgroup.ProxyGroup)
		if !ok {
			break
		}
		name = group.Now()
		for _, pd := range group.Providers() {
			path[pd.Name()] = name
		}
	}
	return path
}
