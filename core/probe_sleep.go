package main

import (
	"github.com/metacubex/mihomo/adapter/provider"
	P "github.com/metacubex/mihomo/constant/provider"
	"time"
)

// All fields and callbacks are serialized by runLock. The IPC server
// dispatches concurrently, so a delayed wake must never undo a later sleep.
type probePhase uint8

const (
	normalProbes probePhase = iota
	sleeping
	settling
	selectedOnly
)

type probePower struct {
	sequence float64
	phase    probePhase
	timer    *time.Timer
}

var power probePower

func (p *probePower) transition(asleep bool, seq float64) bool {
	if seq <= p.sequence {
		return false
	}
	p.sequence = seq
	if asleep {
		p.phase = sleeping
	} else {
		p.phase = settling
	}
	return true
}

func setProbeSleep(data any) bool {
	args, ok := data.(map[string]any)
	if !ok {
		return false
	}
	asleep, valid := args["asleep"].(bool)
	seq, ok := args["sequence"].(float64)
	if !valid || !ok || seq <= 0 {
		return false
	}
	runLock.Lock()
	defer runLock.Unlock()
	if !power.transition(asleep, seq) {
		return true
	}
	if power.timer != nil {
		power.timer.Stop()
		power.timer = nil
	}
	observePower(asleep)
	pauseProbes()
	if !asleep {
		scheduleWake(seq, 10*time.Second, selectedOnly)
	}
	return true
}

func scheduleWake(seq float64, delay time.Duration, phase probePhase) {
	power.timer = time.AfterFunc(delay, func() {
		runLock.Lock()
		defer runLock.Unlock()
		if power.sequence != seq {
			return
		}
		power.timer = nil
		power.phase = phase
		resumeProbes()
		if phase == selectedOnly {
			scheduleWake(seq, 15*time.Second, normalProbes)
		}
	})
}

func resumeSelected(providers map[string]P.ProxyProvider, selected map[string]string) {
	subset := make(map[string]P.ProxyProvider)
	for name := range selected {
		if pd, ok := providers[name]; ok {
			subset[name] = pd
		}
	}
	provider.ResumeHealthChecks(subset, selected)
}
