// Package call connects two sides of a video call over portal. It is what
// the Android app (through gomobile) and the PC program share: WebRTC does
// the media in each, and this package carries its packets and messages.
//
// Its API only uses types that gomobile can translate.
package call

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"strings"
	"sync"

	"github.com/enriqueesanchz/portal/pkg/portal"
)

const (
	app        = "github.com/enriqueesanchz/portal-call/1"
	maxMessage = 1 << 20
)

// Why a call ended: the kind given to Handler.OnEnded.
const (
	EndHangup = "hangup" // by either side
	EndLost   = "lost"   // the connection broke
	EndTicket = "ticket" // mistyped, expired or used
	EndNoPath = "nopath" // the networks can't reach each other
	EndError  = "error"
)

// Handler follows a call. Its methods are called one at a time, from other
// threads than the UI's.
type Handler interface {
	// OnTicket gives the ticket the other side needs to join.
	OnTicket(ticket string)
	// OnProgress says what is being done to connect.
	OnProgress(text string)
	// OnConnected says that messages can be sent. The caller, who made the
	// ticket, must send the WebRTC offer.
	OnConnected(caller bool)
	// OnMessage gives a message sent by the other side.
	OnMessage(json string)
	// OnEnded is the last one, and comes exactly once.
	OnEnded(kind, reason string)
}

// Call is one call, from start to end.
type Call struct {
	h      Handler
	ctx    context.Context
	cancel context.CancelFunc
	out    chan []byte
	events sync.Mutex // one Handler call at a time

	mu    sync.Mutex
	relay *relay

	stun, dht []string
	relayIP   netip.Addr
}

// NewCall prepares a call. Then use Start or Join, once.
func NewCall(h Handler) *Call {
	ctx, cancel := context.WithCancel(context.Background())
	return &Call{h: h, ctx: ctx, cancel: cancel, out: make(chan []byte, 64),
		relayIP: netip.AddrFrom4([4]byte{127, 0, 0, 1})}
}

// SetServers replaces the public STUN servers and DHT nodes, given as
// comma-separated host:port. An empty list keeps the public ones.
func (c *Call) SetServers(stun, dht string) {
	split := func(s string) []string {
		return strings.FieldsFunc(s, func(r rune) bool { return r == ',' || r == ' ' })
	}
	c.stun, c.dht = split(stun), split(dht)
}

// SetRelayIP makes WebRTC reach us at another address of this machine than
// 127.0.0.1, which Firefox refuses to use. Only IPv4 works.
func (c *Call) SetRelayIP(ip string) error {
	a, err := netip.ParseAddr(ip)
	if err != nil || !a.Is4() {
		return fmt.Errorf("not an IPv4 address: %q", ip)
	}
	c.relayIP = a
	return nil
}

// CheckTicket returns a ticket the way Join wants it, from a typed or pasted
// one or from a portal-call: link, or fails if it is not one.
func CheckTicket(text string) (string, error) {
	text = strings.TrimSpace(text)
	if i := strings.Index(strings.ToLower(text), Scheme); i >= 0 {
		text = text[i+len(Scheme):]
	}
	return portal.ParseTicket(text)
}

// Scheme starts the links, and the QR codes, that carry a ticket.
const Scheme = "portal-call:"

// Start creates a ticket and waits for the other side.
func (c *Call) Start() {
	go c.run(true, portal.Host)
}

// Join calls who made the ticket.
func (c *Call) Join(ticket string) {
	go c.run(false, func(ctx context.Context, cfg portal.Config) (*portal.Session, error) {
		t, err := CheckTicket(ticket)
		if err != nil {
			return nil, err
		}
		return portal.Join(ctx, cfg, t)
	})
}

// Close hangs up, or gives up connecting.
func (c *Call) Close() { c.cancel() }

// Send sends a message, a JSON object with a "type", to the other side.
// Offers and answers have their SDP in "sdp".
func (c *Call) Send(message string) error {
	c.mu.Lock()
	r := c.relay
	c.mu.Unlock()
	if r == nil {
		return errors.New("not connected")
	}
	b, err := editSDP(message, func(sdp string) string {
		r.setLocal(ufrag(sdp))
		return stripCandidates(sdp)
	})
	if err != nil {
		return err
	}
	select {
	case c.out <- b:
		return nil
	case <-c.ctx.Done():
		return errors.New("the call ended")
	}
}

// editSDP rewrites a message's SDP, if it has one.
func editSDP(message string, edit func(string) string) ([]byte, error) {
	var m map[string]any
	if err := json.Unmarshal([]byte(message), &m); err != nil {
		return nil, err
	}
	if sdp, ok := m["sdp"].(string); ok {
		m["sdp"] = edit(sdp)
	}
	b, err := json.Marshal(m)
	if err == nil && len(b) > maxMessage {
		err = errors.New("message too long")
	}
	return b, err
}

func (c *Call) emit(f func()) {
	c.events.Lock()
	defer c.events.Unlock()
	f()
}

func (c *Call) run(caller bool, dial func(context.Context, portal.Config) (*portal.Session, error)) {
	err := c.talk(caller, dial)
	hungUp := c.ctx.Err() != nil
	c.cancel()
	kind, reason := explain(err)
	if hungUp {
		kind, reason = EndHangup, "Call ended"
	}
	c.emit(func() { c.h.OnEnded(kind, reason) })
}

func (c *Call) talk(caller bool, dial func(context.Context, portal.Config) (*portal.Session, error)) error {
	cfg := portal.Config{
		App:      app,
		STUN:     c.stun,
		DHT:      c.dht,
		OnTicket: func(t string) { c.emit(func() { c.h.OnTicket(t) }) },
		OnEvent: func(e portal.Event) {
			if text := progress(e); text != "" {
				c.emit(func() { c.h.OnProgress(text) })
			}
		},
	}
	sess, err := dial(c.ctx, cfg)
	if err != nil {
		return err
	}
	defer sess.Close()
	stop := context.AfterFunc(c.ctx, func() { sess.Close() })
	defer stop()

	r, err := newRelay(sess, c.relayIP)
	if err != nil {
		return err
	}
	go r.run()

	// One stream carries all messages. The caller opens it, and an empty
	// message makes the other side see it.
	var st *portal.Stream
	if caller {
		st, err = sess.OpenStream(c.ctx)
	} else {
		st, err = sess.AcceptStream(c.ctx)
	}
	if err != nil {
		return err
	}
	defer st.Close()
	if err := writeMessage(st, nil); err != nil {
		return err
	}
	c.mu.Lock()
	c.relay = r
	c.mu.Unlock()
	c.emit(func() { c.h.OnConnected(caller) })

	go func() {
		for {
			select {
			case b := <-c.out:
				if writeMessage(st, b) != nil {
					return
				}
			case <-sess.Done():
				return
			}
		}
	}()
	in := bufio.NewReader(st)
	for {
		b, err := readMessage(in)
		if err != nil {
			if end := sess.Err(); end != nil {
				return end
			}
			return err
		}
		if len(b) == 0 {
			continue
		}
		b, err = editSDP(string(b), func(sdp string) string {
			r.setRemote(ufrag(sdp))
			return addCandidate(sdp, r.addr())
		})
		if err != nil {
			return fmt.Errorf("the other side sent a bad message: %w", err)
		}
		c.emit(func() { c.h.OnMessage(string(b)) })
	}
}

func writeMessage(w io.Writer, b []byte) error {
	_, err := w.Write(append(binary.BigEndian.AppendUint32(nil, uint32(len(b))), b...))
	return err
}

func readMessage(r io.Reader) ([]byte, error) {
	var size [4]byte
	if _, err := io.ReadFull(r, size[:]); err != nil {
		return nil, err
	}
	n := binary.BigEndian.Uint32(size[:])
	if n > maxMessage {
		return nil, errors.New("message too long")
	}
	b := make([]byte, n)
	_, err := io.ReadFull(r, b)
	return b, err
}

func progress(e portal.Event) string {
	if e.Done {
		return ""
	}
	switch e.Step {
	case portal.StepNetwork:
		return "Checking your network…"
	case portal.StepWait:
		return "Waiting for the other side…"
	case portal.StepLookup:
		return "Looking for the other side…"
	case portal.StepPunch:
		return "Finding a direct path…"
	case portal.StepSecure:
		return "Securing the connection…"
	}
	return ""
}

// explain says why a call ended in words for the user.
func explain(err error) (kind, reason string) {
	switch {
	case errors.Is(err, portal.ErrClosed):
		return EndHangup, "The other side hung up"
	case errors.Is(err, portal.ErrUnreachable):
		return EndLost, "Connection lost"
	case errors.Is(err, portal.ErrTicketInvalid):
		return EndTicket, "That is not a valid ticket"
	case errors.Is(err, portal.ErrTicketUsed):
		return EndTicket, "This ticket was already used. Make a new one"
	case errors.Is(err, portal.ErrTicketExpired):
		return EndTicket, "Nobody joined in time. Make a new ticket"
	case errors.Is(err, portal.ErrTicketNotFound):
		return EndTicket, "Nobody is waiting with this ticket. It may have expired"
	case errors.Is(err, portal.ErrUDPBlocked):
		return EndNoPath, "This network blocks calls (UDP). Try another one"
	case errors.Is(err, portal.ErrNoPath):
		return EndNoPath, "Your two networks can't reach each other directly. " +
			"It usually works if one of you changes to Wi-Fi"
	case errors.Is(err, portal.ErrApp):
		return EndError, "The other side runs something else, or another version"
	}
	return EndError, "Call failed: " + err.Error()
}
