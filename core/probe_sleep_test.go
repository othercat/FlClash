package main

import (
	"testing"
	"time"
)

func TestProbeSleepOrdersAndCancels(t *testing.T) {
	old := power
	defer func() {
		runLock.Lock()
		defer runLock.Unlock()
		if power.timer != nil {
			power.timer.Stop()
		}
		power = old
	}()
	if setProbeSleep(nil) || setProbeSleep(map[string]any{"sequence": 1.0}) {
		t.Fatal("invalid IPC accepted")
	}
	send := func(asleep bool, seq float64) {
		if !setProbeSleep(map[string]any{"asleep": asleep, "sequence": seq}) {
			t.Fatal("event refused")
		}
	}
	send(true, 1)
	if power.phase != sleeping || power.timer != nil {
		t.Fatal("sleep scheduled work")
	}
	send(false, 2)
	pending := power.timer
	send(false, 2)
	if power.phase != settling || pending == nil || power.timer != pending {
		t.Fatal("retry reset wake")
	}
	send(true, 3)
	send(false, 2)
	if power.phase != sleeping || power.timer != nil || pending.Stop() {
		t.Fatal("obsolete wake survived")
	}
}

func TestProbeWakePhases(t *testing.T) {
	runLock.Lock()
	old := power
	power = probePower{sequence: 4, phase: settling}
	scheduleWake(4, time.Millisecond, selectedOnly)
	runLock.Unlock()
	defer func() {
		runLock.Lock()
		defer runLock.Unlock()
		if power.timer != nil {
			power.timer.Stop()
		}
		power = old
	}()
	for _, phase := range []probePhase{selectedOnly, normalProbes} {
		deadline := time.Now().Add(time.Second)
		for {
			runLock.Lock()
			ok := power.phase == phase
			if ok && phase == selectedOnly {
				power.timer.Stop()
				scheduleWake(4, time.Millisecond, normalProbes)
			}
			runLock.Unlock()
			if ok {
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("phase missing", phase)
			}
			time.Sleep(time.Millisecond)
		}
	}
}
