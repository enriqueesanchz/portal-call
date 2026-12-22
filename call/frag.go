package call

import (
	"encoding/binary"
	"errors"

	"github.com/enriqueesanchz/portal/pkg/portal"
)

// WebRTC packets can be a bit larger than what fits in a portal datagram
// until the path is measured, so those are sent in parts:
//
//	0 packet                    a whole packet
//	1 id(2) index(1) count(1) part
const (
	fragWhole  = 0
	fragPart   = 1
	partHeader = 5
	maxPending = 32 // incomplete packets the receiver keeps
)

type splitter struct {
	send func([]byte) error
	id   uint16
}

func (s *splitter) write(p []byte) error {
	err := s.send(append([]byte{fragWhole}, p...))
	var large *portal.DatagramTooLargeError
	if !errors.As(err, &large) {
		return err
	}
	size := large.Max - partHeader
	if size <= 0 {
		return err
	}
	count := (len(p) + size - 1) / size
	if count > 255 {
		return err
	}
	s.id++
	for i := range count {
		b := binary.BigEndian.AppendUint16([]byte{fragPart}, s.id)
		b = append(b, byte(i), byte(count))
		b = append(b, p[i*size:min(len(p), (i+1)*size)]...)
		if err := s.send(b); err != nil {
			return err
		}
	}
	return nil
}

type pending struct {
	parts [][]byte
	have  int
}

type joiner struct {
	packets map[uint16]*pending
	order   []uint16 // oldest first
}

// read takes a datagram and returns the packet it completes, or nil.
func (j *joiner) read(b []byte) []byte {
	if len(b) > 1 && b[0] == fragWhole {
		return b[1:]
	}
	if len(b) <= partHeader || b[0] != fragPart {
		return nil
	}
	id, index, count := binary.BigEndian.Uint16(b[1:]), int(b[3]), int(b[4])
	if index >= count {
		return nil
	}
	if j.packets == nil {
		j.packets = map[uint16]*pending{}
	}
	p := j.packets[id]
	if p == nil {
		if len(j.order) == maxPending {
			delete(j.packets, j.order[0])
			j.order = j.order[1:]
		}
		p = &pending{parts: make([][]byte, count)}
		j.packets[id] = p
		j.order = append(j.order, id)
	}
	if len(p.parts) != count || p.parts[index] != nil {
		return nil
	}
	p.parts[index] = b[partHeader:]
	if p.have++; p.have < count {
		return nil
	}
	delete(j.packets, id)
	for i, o := range j.order {
		if o == id {
			j.order = append(j.order[:i], j.order[i+1:]...)
			break
		}
	}
	var out []byte
	for _, part := range p.parts {
		out = append(out, part...)
	}
	return out
}
