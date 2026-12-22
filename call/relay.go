package call

import (
	"bytes"
	"context"
	"encoding/binary"
	"net"
	"net/netip"
	"sync"
	"time"

	"github.com/enriqueesanchz/portal/pkg/portal"
)

const (
	// maxQueueDelay is how long a packet may wait to be sent. Later it is of
	// no use to a live call, and dropping it tells WebRTC to send less.
	maxQueueDelay = 200 * time.Millisecond
	// relatchAfter is how long WebRTC's socket must be silent before we
	// follow it to another one. It sends something every second or so.
	relatchAfter = 5 * time.Second
)

// relay is a UDP socket on this machine that WebRTC takes for the peer. What it
// receives goes to the other side's relay over the session, and comes out
// there towards that side's WebRTC.
type relay struct {
	conn *net.UDPConn
	sess *portal.Session

	mu          sync.Mutex
	local       string // ICE user name fragments
	remote      string
	webrtc      netip.AddrPort // where our WebRTC sends from
	lastFromApp time.Time
}

func newRelay(sess *portal.Session) (*relay, error) {
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: localIP()})
	if err != nil {
		return nil, err
	}
	c.SetReadBuffer(1 << 20)
	c.SetWriteBuffer(1 << 20)
	return &relay{conn: c, sess: sess}, nil
}

// localIP returns this machine's IPv4 address, or 127.0.0.1 if it has none.
//
// The relay can't always be on 127.0.0.1 because Firefox refuses it, on either
// side: as the address of its own relay, and as the address that the other
// side's WebRTC says it sees Firefox at, which is that side's relay.
func localIP() net.IP {
	c, err := net.Dial("udp4", "192.0.2.1:9") // sends nothing
	if err != nil {
		return net.IPv4(127, 0, 0, 1)
	}
	defer c.Close()
	return c.LocalAddr().(*net.UDPAddr).IP
}

func (r *relay) addr() netip.AddrPort {
	a := r.conn.LocalAddr().(*net.UDPAddr).AddrPort()
	return netip.AddrPortFrom(a.Addr().Unmap(), a.Port())
}

// run carries packets until the session ends, and then closes the socket.
func (r *relay) run() {
	type packet struct {
		b  []byte
		at time.Time
	}
	queue := make(chan packet, 512)
	go func() {
		<-r.sess.Done()
		r.conn.Close()
	}()
	go func() {
		s := splitter{send: r.sess.SendDatagram}
		for {
			select {
			case p := <-queue:
				if time.Since(p.at) < maxQueueDelay {
					s.write(p.b)
				}
			case <-r.sess.Done():
				return
			}
		}
	}()
	go func() {
		var j joiner
		for {
			b, err := r.sess.ReceiveDatagram(context.Background())
			if err != nil {
				return
			}
			r.mu.Lock()
			to := r.webrtc
			r.mu.Unlock()
			if p := j.read(b); p != nil && to.IsValid() {
				r.conn.WriteToUDPAddrPort(p, to)
			}
		}
	}()
	buf := make([]byte, 65536)
	for {
		n, from, err := r.conn.ReadFromUDPAddrPort(buf)
		if err != nil {
			if r.sess.Err() != nil {
				return
			}
			continue // such as WebRTC's socket being gone (ICMP)
		}
		if !r.fromWebRTC(buf[:n], from) {
			continue
		}
		select {
		case queue <- packet{bytes.Clone(buf[:n]), time.Now()}:
		default:
		}
	}
}

func (r *relay) setLocal(ufrag string) {
	r.mu.Lock()
	r.local = ufrag
	r.mu.Unlock()
}

func (r *relay) setRemote(ufrag string) {
	r.mu.Lock()
	r.remote = ufrag
	r.mu.Unlock()
}

// fromWebRTC reports whether a packet is from our WebRTC, on the socket we
// chose. WebRTC tries one socket per network interface; answers must go back
// to the one that asked, so we keep to the first that sends a connectivity
// check, and the others fail.
func (r *relay) fromWebRTC(b []byte, from netip.AddrPort) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := time.Now()
	if ip := from.Addr().Unmap(); !ip.IsLoopback() && ip != r.addr().Addr() {
		return false // not from this machine
	}
	if from != r.webrtc {
		if r.webrtc.IsValid() && now.Sub(r.lastFromApp) < relatchAfter {
			return false
		}
		if !isCheck(b, r.remote+":"+r.local) || r.local == "" || r.remote == "" {
			return false
		}
		r.webrtc = from
	}
	r.lastFromApp = now
	return true
}

// isCheck reports whether b is a STUN binding request with this USERNAME,
// which other programs on this machine don't know.
func isCheck(b []byte, user string) bool {
	return len(b) >= 20 && binary.BigEndian.Uint16(b) == 1 &&
		binary.BigEndian.Uint32(b[4:]) == 0x2112A442 && bytes.Contains(b[20:], []byte(user))
}
