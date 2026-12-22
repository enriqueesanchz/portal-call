package call

import (
	"fmt"
	"net/netip"
	"strings"
)

// WebRTC would look for its own path to the peer. We already have one, so
// each side's SDP goes out without addresses, and arrives with a single one:
// our local relay, which carries the packets over portal.

// stripCandidates removes every address from an SDP.
func stripCandidates(sdp string) string {
	var out []string
	for _, l := range lines(sdp) {
		if !strings.HasPrefix(l, "a=candidate:") && l != "a=end-of-candidates" {
			out = append(out, l)
		}
	}
	return strings.Join(out, "\r\n") + "\r\n"
}

// addCandidate makes addr the only address in an SDP. Everything
// is bundled, so only the first media section needs it.
func addCandidate(sdp string, addr netip.AddrPort) string {
	add := []string{
		fmt.Sprintf("a=candidate:1 1 udp 2130706431 %s %d typ host", addr.Addr(), addr.Port()),
		"a=end-of-candidates",
	}
	var out []string
	media := 0
	for _, l := range lines(stripCandidates(sdp)) {
		if strings.HasPrefix(l, "m=") {
			if media++; media == 2 {
				out = append(out, add...)
			}
		}
		out = append(out, l)
	}
	if media == 1 {
		out = append(out, add...)
	}
	return strings.Join(out, "\r\n") + "\r\n"
}

// ufrag returns the SDP's ICE user name fragment.
func ufrag(sdp string) string {
	for _, l := range lines(sdp) {
		if u, ok := strings.CutPrefix(l, "a=ice-ufrag:"); ok {
			return u
		}
	}
	return ""
}

func lines(sdp string) []string {
	return strings.Split(strings.TrimRight(strings.ReplaceAll(sdp, "\r\n", "\n"), "\n"), "\n")
}
