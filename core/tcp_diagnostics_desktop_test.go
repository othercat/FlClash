//go:build !cgo

package main

import (
	"bytes"
	"net"
	"testing"
	"time"

	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
)

// Exercise the desktop frame writer without changing a real service or socket.
func TestTimingCaptureDesktopFrame(t *testing.T) {
	oldConn, oldLevel := conn, log.Level()
	reader, writer := net.Pipe()
	conn = writer
	log.SetLevel(log.ERROR)
	defer func() {
		handleStopLog()
		reader.Close()
		writer.Close()
		conn = oldConn
		log.SetLevel(oldLevel)
	}()
	_ = reader.SetDeadline(time.Now().Add(3 * time.Second))
	_ = writer.SetDeadline(time.Now().Add(3 * time.Second))
	handleStartLog()
	active := capture
	handleStartLog()
	if capture != active {
		t.Fatal("duplicate subscription")
	}
	active.offer(tunnel.TCPDiagnostic{Outcome: "reply", ResolveResult: "ok", Attempts: 1})
	active.offer(tunnel.TCPDiagnostic{Outcome: "dial_failed", Failure: "timeout", FirstUpload: -1, FirstReply: -1})
	frame, err := readFrame(reader)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(frame, []byte(`"type":"log"`)) || !bytes.Contains(frame, []byte("dial_failed cause=timeout")) {
		t.Fatal("did not receive an error timing frame")
	}
	handleStopLog()
	handleStopLog()
	if capture != nil || !active.stopped.Load() {
		t.Fatal("capture still running")
	}
}
