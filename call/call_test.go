package call

import (
	"bytes"
	"errors"
	"fmt"
	"math/rand/v2"
	"net"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/enriqueesanchz/portal/pkg/portal"
)

func TestFragments(t *testing.T) {
	var got [][]byte
	var j joiner
	var sent [][]byte
	s := splitter{send: func(b []byte) error {
		if len(b) > 100 {
			return &portal.DatagramTooLargeError{Max: 100}
		}
		sent = append(sent, bytes.Clone(b))
		return nil
	}}
	for _, n := range []int{1, 99, 100, 95, 190, 191, 1300} {
		sent, got = nil, nil
		p := make([]byte, n)
		for i := range p {
			p[i] = byte(rand.Int())
		}
		if err := s.write(p); err != nil {
			t.Fatal(err)
		}
		rand.Shuffle(len(sent), func(a, b int) { sent[a], sent[b] = sent[b], sent[a] })
		for _, b := range sent {
			if out := j.read(b); out != nil {
				got = append(got, out)
			}
		}
		if len(got) != 1 || !bytes.Equal(got[0], p) {
			t.Errorf("%d bytes: did not survive", n)
		}
	}
	// Lost parts don't pile up, and garbage is ignored.
	for i := range 1000 {
		j.read([]byte{fragPart, byte(i >> 8), byte(i), 0, 2, 1})
	}
	if len(j.packets) > maxPending || len(j.order) > maxPending {
		t.Errorf("%d incomplete packets kept", len(j.packets))
	}
	for _, b := range [][]byte{nil, {0}, {1}, {1, 0, 0, 5, 2, 1}, {1, 0, 0, 0, 0, 1}, {9, 9}} {
		if j.read(b) != nil {
			t.Errorf("%v accepted", b)
		}
	}
}

func TestSDP(t *testing.T) {
	sdp := "v=0\r\nm=audio 9 X\r\na=ice-ufrag:abcd\r\na=candidate:1 1 udp 1 10.0.0.1 5 typ host\r\na=mid:0\r\nm=video 9 X\r\na=mid:1\r\n"
	out := addCandidate(sdp, netip.MustParseAddrPort("127.0.0.1:1234"))
	want := "v=0\r\nm=audio 9 X\r\na=ice-ufrag:abcd\r\na=mid:0\r\n" +
		"a=candidate:1 1 udp 2130706431 127.0.0.1 1234 typ host\r\na=end-of-candidates\r\nm=video 9 X\r\na=mid:1\r\n"
	if out != want {
		t.Errorf("got %q", out)
	}
	if s := stripCandidates(out); strings.Contains(s, "candidate") {
		t.Errorf("left in %q", s)
	}
	if ufrag(sdp) != "abcd" {
		t.Error("wrong ufrag")
	}
}

func TestCheckTicket(t *testing.T) {
	if _, err := CheckTicket("portal-call:nope"); !errors.Is(err, portal.ErrTicketInvalid) {
		t.Error(err)
	}
	const ticket = "aaaqeayeaudaocajbifqydiob4ibceqtcqkrmfyydenbwha5dyp73lzo"
	for _, prefix := range []string{"", Scheme, Scheme + "///", Link, "Join me: " + Link} {
		if got, err := CheckTicket(prefix + ticket + "\n"); err != nil || got != ticket {
			t.Errorf("%q: got %q, %v", prefix, got, err)
		}
	}
}

type recorder struct{ events chan string }

func (r recorder) OnTicket(s string)     { r.events <- "ticket " + s }
func (r recorder) OnProgress(string)     {}
func (r recorder) OnConnected(c bool)    { r.events <- fmt.Sprint("connected ", c) }
func (r recorder) OnMessage(s string)    { r.events <- "message " + s }
func (r recorder) OnEnded(k, why string) { r.events <- "ended " + k + ": " + why }
func (r recorder) want(t *testing.T, prefix string) string {
	t.Helper()
	select {
	case e := <-r.events:
		if !strings.HasPrefix(e, prefix) {
			t.Fatalf("got %q, want %q", e, prefix)
		}
		return strings.TrimPrefix(e, prefix)
	case <-time.After(30 * time.Second):
		t.Fatalf("no %q", prefix)
	}
	return ""
}

// check is a STUN binding request as WebRTC sends it, padded to size.
func check(user string, size int) []byte {
	b := append([]byte{0, 1, 0, 0, 0x21, 0x12, 0xA4, 0x42}, make([]byte, 12)...)
	b = append(b, user...)
	return append(b, make([]byte, size-len(b))...)
}

// TestCall runs a whole call through real sessions, with plain sockets in
// WebRTC's place. It needs portal-infra: see the Makefile.
func TestCall(t *testing.T) {
	infra := os.Getenv("PORTAL_INFRA")
	if infra == "" {
		t.Skip("PORTAL_INFRA not set")
	}
	a, b := recorder{make(chan string, 99)}, recorder{make(chan string, 99)}
	ca, cb := NewCall(a), NewCall(b)
	for _, c := range []*Call{ca, cb} {
		c.SetServers(infra+":3478,"+infra+":3479", infra+":6881")
	}
	defer cb.Close()
	ca.Start()
	ticket := a.want(t, "ticket ")
	cb.Join(Scheme + strings.ToUpper(ticket))
	a.want(t, "connected true")
	b.want(t, "connected false")

	sdp := func(kind, ufrag string) string {
		return fmt.Sprintf(`{"type":%q,"sdp":"v=0\r\nm=audio 9 X\r\na=ice-ufrag:%s\r\na=candidate:secret\r\n"}`, kind, ufrag)
	}
	if err := ca.Send(sdp("offer", "aaaa")); err != nil {
		t.Fatal(err)
	}
	offer := b.want(t, "message ")
	if strings.Contains(offer, "secret") || !strings.Contains(offer, cb.relay.addr().Addr().String()) {
		t.Fatal(offer)
	}
	if err := cb.Send(sdp("answer", "bbbb")); err != nil {
		t.Fatal(err)
	}
	a.want(t, "message ")

	// A "WebRTC" on each side, plus a stranger that must be ignored.
	dial := func(c *Call) net.Conn {
		conn, err := net.Dial("udp", c.relay.addr().String())
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { conn.Close() })
		return conn
	}
	dial(ca).Write([]byte("stranger"))
	wa, wb := dial(ca), dial(cb)
	wb.Write(check("aaaa:bbbb", 60)) // opens the way back
	time.Sleep(200 * time.Millisecond)
	for _, size := range []int{100, 1200, 1400} {
		p := check("bbbb:aaaa", size)
		wa.Write(p)
		buf := make([]byte, 2000)
		wb.SetReadDeadline(time.Now().Add(5 * time.Second))
		n, err := wb.Read(buf)
		if err != nil || !bytes.Equal(buf[:n], p) {
			t.Fatalf("%d bytes: got %d, %v", size, n, err)
		}
	}
	ca.Close()
	a.want(t, "ended hangup: Call ended")
	b.want(t, "ended hangup: The other side hung up")
}
