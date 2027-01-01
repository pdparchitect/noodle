// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

package main

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"testing"
	"time"

	"github.com/pion/webrtc/v4"
)

func TestInputLimits(t *testing.T) {
	for _, b := range [][]byte{
		{0, 0, 0, 0, 'A'}, {0xff, 0xff, 0xff, 0xff, 'A'}, {0, 1, 0, 2, 'A'}, {0, 0, 0, 1, 'A'},
		{0, 0, 0, 1, 'P'}, {0, 0, 4, 253, 'P'}, {0, 0, 0, 2, 'X', 1}, {0, 0, 0, 1, 'R'}, {0, 0, 0, 2, 'A', 0xff},
	} {
		if _, err := readFrame(bytes.NewReader(b)); err != invalid {
			t.Fatalf("bad frame %x: %v", b, err)
		}
	}
	for _, b := range [][]byte{{0}, {0, 0, 0, 3, 'A', 'x'}, {0, 0, 0, 2, 'P'}} {
		if _, err := readFrame(bytes.NewReader(b)); err != io.ErrUnexpectedEOF {
			t.Fatalf("truncated %x: %v", b, err)
		}
	}
	var buf bytes.Buffer
	for _, f := range []frame{{'A', bytes.Repeat([]byte("a"), maxSDP)}, {'P', make([]byte, maxPacket)}, {'X', nil}} {
		if err := writeFrame(&buf, f); err != nil {
			t.Fatal(err)
		}
		got, err := readFrame(&buf)
		if err != nil || got.tag != f.tag || !bytes.Equal(got.body, f.body) {
			t.Fatalf("round trip %c: %v", f.tag, err)
		}
	}
}

func loopback() webrtc.SettingEngine {
	var se webrtc.SettingEngine
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetIncludeLoopbackCandidate(true)
	se.SetInterfaceFilter(func(i string) bool { return i == "lo" })
	se.SetIPFilter(func(ip net.IP) bool { return ip.IsLoopback() })
	se.SetRemoteIPFilter(func(ip net.IP) bool { return ip.IsLoopback() })
	return se
}

type fixture struct {
	*testing.T
	parent *io.PipeWriter
	child  *io.PipeReader
	done   chan int
}

func start(t *testing.T) *fixture {
	r, parent := io.Pipe()
	child, w := io.Pipe()
	f := &fixture{t, parent, child, make(chan int, 1)}
	t.Cleanup(func() { parent.Close(); child.Close() })
	go func() { code := run(r, w, loopback()); w.Close(); r.Close(); f.done <- code }()
	return f
}
func (f *fixture) put(tag byte, b []byte) {
	f.Helper()
	if err := writeFrame(f.parent, frame{tag, b}); err != nil {
		f.Fatal(err)
	}
}
func (f *fixture) get(tag byte) []byte {
	f.Helper()
	result := make(chan []byte, 1)
	go func() {
		var n uint32
		if binary.Read(f.child, binary.BigEndian, &n) != nil || n < 1 || n > maxSDP+1 {
			result <- nil
			return
		}
		b := make([]byte, n)
		if _, err := io.ReadFull(f.child, b); err != nil {
			result <- nil
			return
		}
		result <- b
	}()
	select {
	case b := <-result:
		if len(b) == 0 || b[0] != tag {
			f.Fatalf("missing %c frame", tag)
		}
		return b[1:]
	case <-time.After(5 * time.Second):
		f.Fatalf("timeout on %c", tag)
	}
	return nil
}
func (f *fixture) exit(expected int) {
	f.Helper()
	select {
	case code := <-f.done:
		if code != expected {
			f.Fatalf("exit %d, expected %d", code, expected)
		}
	case <-time.After(2 * time.Second):
		f.Fatal("helper did not stop")
	}
}

func TestParentCloseBeforeAnswer(t *testing.T) {
	f := start(t)
	f.get('O')
	f.parent.Close()
	f.exit(0)
}

func TestErrorsDoNotRepeatInput(t *testing.T) {
	for _, tc := range []struct {
		tag    byte
		reason string
	}{{'A', "answer"}, {'?', "frame"}} {
		f := start(t)
		f.get('O')
		if tc.tag == 'A' {
			f.put(tc.tag, []byte("private invalid content"))
		} else {
			f.put(tc.tag, nil)
		}
		if string(f.get('F')) != tc.reason {
			t.Fatal("unexpected error frame")
		}
		f.exit(1)
	}
}

func TestAudioAndEventChannel(t *testing.T) {
	pc, tx, err := newPeer(loopback())
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()
	opened := make(chan struct{}, 1)
	pc.OnDataChannel(func(dc *webrtc.DataChannel) {
		if dc.Label() == "oai-events" {
			dc.OnOpen(func() { opened <- struct{}{} })
		}
	})
	pc.OnTrack(func(tr *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		p, _, err := tr.ReadRTP()
		if err == nil {
			_ = tx.WriteRTP(p)
		}
	})
	f := start(t)
	offer := f.get('O')
	if !bytes.Contains(offer, []byte("a=candidate:")) {
		t.Fatal("missing ICE candidate")
	}
	if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: string(offer)}); err != nil {
		t.Fatal(err)
	}
	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		t.Fatal(err)
	}
	done := webrtc.GatheringCompletePromise(pc)
	if err := pc.SetLocalDescription(answer); err != nil {
		t.Fatal(err)
	}
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("gather")
	}
	f.put('A', []byte(pc.LocalDescription().SDP))
	if len(f.get('R')) != 0 {
		t.Fatal("unexpected ready payload")
	}
	select {
	case <-opened:
	case <-time.After(3 * time.Second):
		t.Fatal("no event channel")
	}
	silence := []byte{0xf8, 0xff, 0xfe}
	f.put('P', silence)
	if !bytes.Equal(f.get('P'), silence) {
		t.Fatal("audio did not return intact")
	}
	f.put('X', nil)
	f.exit(0)
}

func TestAudioClockPauseAndNoDrift(t *testing.T) {
	now := time.Unix(42, 0)
	clock := audioClock{sequence: 65534, timestamp: 0xfffffff0}
	last := clock.packet(now, nil)
	if !last.Marker {
		t.Fatal("first talkspurt")
	}
	// Alternate individual delays to catch a clock that drifts with scheduling.
	next := func(elapsed time.Duration, ticks uint32, marker bool) {
		t.Helper()
		now = now.Add(elapsed)
		p := clock.packet(now, nil)
		if p.Timestamp-last.Timestamp != ticks || p.SequenceNumber != last.SequenceNumber+1 || p.Marker != marker {
			t.Fatalf("after %v: advanced %d ticks and %d packets, marker %v", elapsed, p.Timestamp-last.Timestamp, p.SequenceNumber-last.SequenceNumber, p.Marker)
		}
		last = p
	}
	for i := 0; i < 10000; i++ {
		next(20*time.Millisecond+time.Duration(i%7-3)*time.Microsecond, 960, false)
	}
	next(59*time.Millisecond, 960, false)
	next(60*time.Millisecond, 2880, true)
	next(20*time.Millisecond, 960, false)
	next(1525*time.Millisecond, 73200, true)
	next(20*time.Millisecond, 960, false)
}
