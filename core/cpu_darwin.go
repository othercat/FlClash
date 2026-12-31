package main

import (
	"fmt"
	"syscall"
	"time"
)

// Reuse the existing monitor tick without creating a wakeup source.
type cpuSample struct {
	at, reported time.Time
	used         time.Duration
}

func (s *cpuSample) sample() {
	var usage syscall.Rusage
	if syscall.Getrusage(syscall.RUSAGE_SELF, &usage) != nil {
		return
	}
	now := time.Now()
	used := time.Duration(usage.Utime.Nano() + usage.Stime.Nano())
	if percent := s.update(now, used); percent > 0 {
		fmt.Printf("[Startup] cpu core=%d\n", percent)
	}
}

func (s *cpuSample) update(now time.Time, used time.Duration) int {
	elapsed := now.Sub(s.at)
	delta := used - s.used
	initial := s.at.IsZero()
	s.at, s.used = now, used
	if initial || elapsed < time.Second || delta <= 0 || now.Sub(s.reported) < time.Minute {
		return 0
	}
	percent := int(float64(delta) * 100 / float64(elapsed))
	if percent < 25 {
		return 0
	}
	s.reported = now
	return percent
}
