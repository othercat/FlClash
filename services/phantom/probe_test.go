package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func probeRequest(t *testing.T, r *routes, name, pass, host string) byte {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	client, server := net.Pipe()
	defer client.Close()
	go func() { defer server.Close(); forward(ctx, server, &service{routes: r}, "fixture") }()
	client.SetDeadline(time.Now().Add(2 * time.Second))
	send := func(b []byte, n int) []byte {
		t.Helper()
		if _, e := client.Write(b); e != nil {
			t.Fatal(e)
		}
		reply, e := readN(client, n)
		if e != nil {
			t.Fatal(e)
		}
		return reply
	}
	if b := send([]byte{5, 1, 2}, 2); b[1] != 2 {
		t.Fatal("missing method")
	}
	auth := append([]byte{1, byte(len(name))}, name...)
	auth = append(append(auth, byte(len(pass))), pass...)
	if b := send(auth, 2); b[1] != 0 {
		return 255
	}
	request := append([]byte{5, 1, 0, 3, byte(len(host))}, host...)
	return send(append(request, 1, 187), 10)[1]
}

func TestProbeControlAndUpstreamHaveDistinctReplies(t *testing.T) {
	for _, tc := range []struct {
		name, answer string
		want         byte
	}{
		{"unknown", "{}", probeSwitchFailed},
		{"rejected", "{\"ok\":false}", probeSwitchFailed},
		{"brokenUpstream", "{\"ok\":true}", probeUpstreamFailed},
	} {
		t.Run(tc.name, func(t *testing.T) {
			control := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				if req.URL.Path != "/consumer/connect" {
					t.Error("unexpected call")
				}
				io.WriteString(w, tc.answer)
			}))
			defer control.Close()
			l, err := net.Listen("tcp4", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer l.Close()
			go func() {
				if c, e := l.Accept(); e == nil {
					c.Close()
				}
			}()
			r := newRoutes(context.Background(), &panel{url: control.URL, client: control.Client()}, map[string]string{"rejected": "a", "brokenUpstream": "b"}, "", l.Addr().(*net.TCPAddr).Port)
			defer r.cancel()
			if got := probeRequest(t, r, tc.name, "fixture:probe", "custom.invalid"); got != tc.want {
				t.Fatalf("reply %d want %d", got, tc.want)
			}
			if r.ctx.Err() != nil {
				t.Fatal("explicit rejection must not reset the engine")
			}
			if got := probeRequest(t, r, tc.name, "incorrect:probe", "custom.invalid"); got != 255 {
				t.Fatal("bad credential accepted")
			}
		})
	}
}

func TestRegularTrafficToProbeHostDoesNotWaitForSwitch(t *testing.T) {
	r := newRoutes(context.Background(), nil, map[string]string{"test": "id"}, "", 0)
	defer r.cancel()
	r.opening = 1 // keep the active route pinned
	if got := probeRequest(t, r, "test", "fixture", "www.gstatic.com"); got != 0 {
		t.Fatal(got)
	}
}

func TestProbeAdmissionRespectsDeadline(t *testing.T) {
	r := newRoutes(context.Background(), nil, nil, "", 0)
	defer r.cancel()
	r.opening = 1
	ctx, cancel := context.WithTimeout(context.Background(), time.Millisecond)
	defer cancel()
	if err := r.admit(ctx, "test", true); err != context.DeadlineExceeded || len(r.queue) != 0 {
		t.Fatal("stale admission", err)
	}
}

func TestColdStartAdmission(t *testing.T) {
	s := &service{}
	s.setStarting(true)
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if s.currentRoutes(ctx, false) != nil {
		t.Fatal("ordinary request should not wait")
	}
	if ctx.Err() != nil {
		t.Fatal("ordinary request waited for login")
	}
	ready := make(chan *routes, 1)
	go func() { ready <- s.currentRoutes(ctx, true) }()
	select {
	case <-ready:
		t.Fatal("probe ran before subscription")
	case <-time.After(5 * time.Millisecond):
	}
	r := newRoutes(ctx, nil, nil, "", 0)
	defer r.cancel()
	s.mu.Lock()
	s.routes = r
	s.mu.Unlock()
	s.setStarting(false)
	if <-ready != r {
		t.Fatal("probe did not resume on login")
	}
}
