package main

import (
	"testing"
	"time"
)

func TestCPUReporting(t *testing.T) {
	var s cpuSample
	now := time.Now()
	for _, v := range [][3]int{{0, 1, 0}, {10, 3, 0}, {20, 6, 30}, {30, 14, 0}, {80, 64, 100}} {
		if got := s.update(now.Add(time.Duration(v[0])*time.Second), time.Duration(v[1])*time.Second); got != v[2] {
			t.Fatal(v, got)
		}
	}
}
