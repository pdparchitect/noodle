// Copyright 2027 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// webrtc-helper serves one call on inherited pipes. No arguments, credentials or logs.
// Each frame is a big-endian uint32 byte count, then a one-byte tag and payload.
// Out: O (offer SDP), R (connected), F (fixed error). In: A (answer SDP), X (close).
// Both: P (one Opus packet, 20 ms into the helper). EOF also ends the call.
package main

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"io"
	"os"
	"time"
	"unicode/utf8"

	"github.com/pion/ice/v4"
	"github.com/pion/logging"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
)

const (
	maxSDP    = 64 << 10
	maxPacket = 1275
)

type frame struct {
	tag  byte
	body []byte
}

var invalid = errors.New("invalid frame")

func readFrame(r io.Reader) (frame, error) {
	var h [5]byte
	if _, err := io.ReadFull(r, h[:]); err != nil {
		return frame{}, err
	}
	n := binary.BigEndian.Uint32(h[:4])
	if n < 1 || n > maxSDP+1 {
		return frame{}, invalid
	}
	f := frame{tag: h[4]}
	switch f.tag {
	case 'X':
		if n != 1 {
			return frame{}, invalid
		}
	case 'A':
		if n == 1 {
			return frame{}, invalid
		}
	case 'P':
		if n == 1 || n > maxPacket+1 {
			return frame{}, invalid
		}
	default:
		return frame{}, invalid
	}
	f.body = make([]byte, n-1)
	if _, err := io.ReadFull(r, f.body); err != nil {
		return frame{}, io.ErrUnexpectedEOF
	}
	if f.tag == 'A' && !utf8.Valid(f.body) {
		return frame{}, invalid
	}
	return f, nil
}

func writeFrame(w io.Writer, f frame) error {
	b := make([]byte, 5+len(f.body))
	binary.BigEndian.PutUint32(b, uint32(1+len(f.body)))
	b[4] = f.tag
	copy(b[5:], f.body)
	n, err := w.Write(b)
	if err == nil && n != len(b) {
		return io.ErrShortWrite
	}
	return err
}

// The process owns these pipes. A blocked sink cannot stall shutdown forever.
// Only one frame is being written at a time, even when RTP arrives in bursts.
func send(w io.Writer, f frame) bool {
	done := make(chan error, 1)
	go func() { done <- writeFrame(w, f) }()
	select {
	case err := <-done:
		return err == nil
	case <-time.After(time.Second):
		return false
	}
}

func readInput(ctx context.Context, r io.Reader, in chan<- frame, cancel context.CancelCauseFunc) {
	for {
		f, err := readFrame(r)
		if err == io.EOF || f.tag == 'X' {
			cancel(nil)
			return
		}
		if err != nil {
			cancel(invalid)
			return
		}
		select {
		case in <- f:
		case <-ctx.Done():
			return
		}
	}
}

// The link sends one 20 ms Opus packet at a time. Three frame periods
// (60 ms) between arrivals distinguish a pause from ordinary pipe jitter.
// Only actual packets consume sequence numbers. The first packet after a
// pause starts a talkspurt at its elapsed 48 kHz timestamp.
type audioClock struct {
	last      time.Time
	sequence  uint16
	timestamp uint32
}

func newAudioClock() audioClock {
	var start [6]byte
	rand.Read(start[:])
	return audioClock{sequence: binary.BigEndian.Uint16(start[:2]), timestamp: binary.BigEndian.Uint32(start[2:])}
}

func (c *audioClock) packet(now time.Time, opus []byte) *rtp.Packet {
	marker := c.last.IsZero()
	if !marker {
		elapsed := now.Sub(c.last)
		marker = elapsed >= 60*time.Millisecond
		if marker {
			c.timestamp += uint32(elapsed/time.Second)*48000 + uint32((elapsed%time.Second)*48000/time.Second)
		} else {
			c.timestamp += 960
		}
	}
	c.last = now
	header := rtp.Header{Version: 2, Marker: marker, SequenceNumber: c.sequence, Timestamp: c.timestamp}
	c.sequence++
	return &rtp.Packet{Header: header, Payload: opus}
}

func newPeer(se webrtc.SettingEngine) (*webrtc.PeerConnection, *webrtc.TrackLocalStaticRTP, error) {
	se.LoggerFactory = &logging.DefaultLoggerFactory{Writer: io.Discard, DefaultLogLevel: logging.LogLevelDisabled}
	se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
	var engine webrtc.MediaEngine
	opus := webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2, SDPFmtpLine: "minptime=10;useinbandfec=1"}
	if err := engine.RegisterCodec(webrtc.RTPCodecParameters{RTPCodecCapability: opus, PayloadType: 111}, webrtc.RTPCodecTypeAudio); err != nil {
		return nil, nil, err
	}
	track, err := webrtc.NewTrackLocalStaticRTP(opus, "voice", "call")
	if err != nil {
		return nil, nil, err
	}
	pc, err := webrtc.NewAPI(webrtc.WithSettingEngine(se), webrtc.WithMediaEngine(&engine)).NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		return nil, nil, err
	}
	sender, err := pc.AddTrack(track)
	if err != nil {
		pc.Close()
		return nil, nil, err
	}
	go func() {
		for {
			if _, _, err := sender.ReadRTCP(); err != nil {
				return
			}
		}
	}()
	return pc, track, nil
}

func call(ctx context.Context, in <-chan frame, out io.Writer, se webrtc.SettingEngine) string {
	pc, track, err := newPeer(se)
	if err != nil {
		return "peer"
	}
	defer pc.Close()
	ready := make(chan struct{}, 1)
	failed := make(chan struct{}, 1)
	packets := make(chan []byte, 5)
	pc.OnConnectionStateChange(func(s webrtc.PeerConnectionState) {
		switch s {
		case webrtc.PeerConnectionStateConnected:
			select {
			case ready <- struct{}{}:
			default:
			}
		case webrtc.PeerConnectionStateFailed:
			select {
			case failed <- struct{}{}:
			default:
			}
		}
	})
	pc.OnTrack(func(remote *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		for {
			p, _, err := remote.ReadRTP()
			if err != nil {
				select {
				case failed <- struct{}{}:
				default:
				}
				return
			}
			if len(p.Payload) == 0 || len(p.Payload) > maxPacket {
				continue
			}
			select {
			case packets <- p.Payload:
			default:
			} // Drop under backpressure instead of building up old speech.
		}
	})
	if _, err := pc.CreateDataChannel("oai-events", nil); err != nil {
		return "channel"
	}
	offer, err := pc.CreateOffer(nil)
	if err != nil {
		return "offer"
	}
	gathered := webrtc.GatheringCompletePromise(pc)
	if pc.SetLocalDescription(offer) != nil {
		return "offer"
	}
	select {
	case <-ctx.Done():
		return ""
	case <-gathered:
	case <-time.After(3 * time.Second):
		return "gather"
	}
	sdp := pc.LocalDescription().SDP
	if len(sdp) == 0 || len(sdp) > maxSDP {
		return "offer"
	}
	if !send(out, frame{'O', []byte(sdp)}) {
		return "pipe"
	}
	answered, connected := false, false
	clock := newAudioClock()
	timer := time.NewTimer(45 * time.Second)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return ""
		case <-timer.C:
			return "timeout"
		case <-failed:
			return "connection"
		case <-ready:
			if !connected {
				timer.Stop()
				if !send(out, frame{'R', nil}) {
					return "pipe"
				}
				connected = true
			}
		case p := <-packets:
			if connected && !send(out, frame{'P', p}) {
				return "pipe"
			}
		case f := <-in:
			switch f.tag {
			case 'A':
				if answered || pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeAnswer, SDP: string(f.body)}) != nil {
					return "answer"
				}
				answered = true
			case 'P':
				if connected && track.WriteRTP(clock.packet(time.Now(), f.body)) != nil {
					return "audio"
				}
			}
		}
	}
}

func run(r io.Reader, w io.Writer, se webrtc.SettingEngine) int {
	ctx, cancel := context.WithCancelCause(context.Background())
	defer cancel(nil)
	in := make(chan frame)
	go readInput(ctx, r, in, cancel)
	reason := call(ctx, in, w, se)
	if context.Cause(ctx) == invalid {
		reason = "frame"
	}
	if reason == "" {
		return 0
	}
	if reason != "pipe" {
		send(w, frame{'F', []byte(reason)})
	}
	return 1
}

func main() { os.Exit(run(os.Stdin, os.Stdout, webrtc.SettingEngine{})) }
