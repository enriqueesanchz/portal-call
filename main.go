// Command portal-call makes video calls from a PC, to another one or to the
// Android app. The call itself runs in a browser page that it serves to this
// machine only.
package main

import (
	"crypto/rand"
	_ "embed"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"sync"
	"time"

	"rsc.io/qr"

	"github.com/enriqueesanchz/portal-call/call"
)

//go:embed web/index.html
var page []byte

// tabGrace is how long the page may be away, such as while it reloads,
// before we hang up.
const tabGrace = 3 * time.Second

type event struct {
	Name string `json:"name"`
	A    any    `json:"a"`
	B    any    `json:"b"`
}

// server runs one call at a time for the page.
type server struct {
	stun, dht string

	mu     sync.Mutex
	call   *call.Call
	events chan event // to the page
	tab    int        // counts connections of the page
}

// handler passes a call's events to the page.
type handler struct{ send func(event) }

func (h handler) OnTicket(t string)      { h.send(event{"ticket", t, call.Link + t}) }
func (h handler) OnProgress(text string) { h.send(event{"progress", text, nil}) }
func (h handler) OnConnected(c bool)     { h.send(event{"connected", c, nil}) }
func (h handler) OnMessage(m string)     { h.send(event{"message", json.RawMessage(m), nil}) }
func (h handler) OnEnded(k, why string)  { h.send(event{"ended", k, why}) }

func (s *server) begin(run func(*call.Call)) {
	s.hangup()
	s.mu.Lock()
	defer s.mu.Unlock()
	var c *call.Call
	c = call.NewCall(handler{func(e event) {
		s.mu.Lock()
		current := s.call == c
		s.mu.Unlock()
		if !current { // the page has moved on
			return
		}
		select {
		case s.events <- e:
		case <-time.After(tabGrace):
		}
	}})
	c.SetServers(s.stun, s.dht)
	s.call = c
	run(c)
}

func (s *server) hangup() {
	s.mu.Lock()
	c := s.call
	s.mu.Unlock()
	if c != nil {
		c.Close()
	}
}

// stream sends the events to the page (server-sent events). Without a page
// there is no call.
func (s *server) stream(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	s.tab++
	tab := s.tab
	s.mu.Unlock()
	w.Header().Set("Content-Type", "text/event-stream")
	fmt.Fprint(w, ": hello\n\n")
	w.(http.Flusher).Flush()
	for {
		select {
		case e := <-s.events:
			b, _ := json.Marshal(e)
			fmt.Fprintf(w, "data: %s\n\n", b)
			w.(http.Flusher).Flush()
		case <-r.Context().Done():
			time.AfterFunc(tabGrace, func() {
				s.mu.Lock()
				gone := s.tab == tab
				s.mu.Unlock()
				if gone {
					s.hangup()
				}
			})
			return
		}
	}
}

func (s *server) routes(host, token string) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write(page)
	})
	mux.HandleFunc("GET /events", s.stream)
	mux.HandleFunc("POST /start", func(http.ResponseWriter, *http.Request) {
		s.begin((*call.Call).Start)
	})
	mux.HandleFunc("POST /join", func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(io.LimitReader(r.Body, 1000))
		t, err := call.CheckTicket(string(b))
		if err != nil {
			http.Error(w, "That is not a valid ticket", http.StatusBadRequest)
			return
		}
		s.begin(func(c *call.Call) { c.Join(t) })
	})
	mux.HandleFunc("POST /send", func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(io.LimitReader(r.Body, 1<<20))
		s.mu.Lock()
		c := s.call
		s.mu.Unlock()
		if c == nil {
			http.Error(w, "no call", http.StatusConflict)
		} else if err := c.Send(string(b)); err != nil {
			http.Error(w, err.Error(), http.StatusConflict)
		}
	})
	mux.HandleFunc("POST /hangup", func(http.ResponseWriter, *http.Request) { s.hangup() })
	mux.HandleFunc("GET /qr", func(w http.ResponseWriter, r *http.Request) {
		code, err := qr.Encode(r.FormValue("text"), qr.M)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Type", "image/png")
		w.Write(code.PNG())
	})
	// Other sites and other users of this machine can reach the port, so
	// everything needs the token that only the page's address has.
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != host || r.FormValue("token") != token {
			http.Error(w, "open the address that portal-call printed", http.StatusForbidden)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		mux.ServeHTTP(w, r)
	})
}

func open(url string) error {
	switch runtime.GOOS {
	case "darwin":
		return exec.Command("open", url).Start()
	case "windows":
		return exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
	}
	return exec.Command("xdg-open", url).Start()
}

func main() {
	log.SetFlags(0)
	log.SetPrefix("portal-call: ")
	noOpen := flag.Bool("no-open", false, "only print the page's address")
	stun := flag.String("stun", os.Getenv("PORTAL_STUN"), "STUN servers, comma-separated (env PORTAL_STUN)")
	dht := flag.String("dht", os.Getenv("PORTAL_DHT"), "DHT bootstrap nodes, comma-separated (env PORTAL_DHT)")
	flag.Usage = func() {
		fmt.Fprintln(flag.CommandLine.Output(), "usage: portal-call [flags] [TICKET or link]")
		flag.PrintDefaults()
	}
	flag.Parse()
	var ticket string
	if flag.NArg() > 0 {
		var err error
		if ticket, err = call.CheckTicket(flag.Arg(0)); err != nil {
			log.Fatal(err)
		}
	}

	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	host, token := l.Addr().String(), rand.Text()
	s := &server{stun: *stun, dht: *dht, events: make(chan event, 16)}
	go func() { log.Fatal(http.Serve(l, s.routes(host, token))) }()

	url := fmt.Sprintf("http://%s/?token=%s", host, token)
	if ticket != "" { // the page fills it in
		url += "#" + ticket
	}
	fmt.Printf("%s\nCtrl+C to quit\n", url)
	if !*noOpen {
		if err := open(url); err != nil {
			log.Printf("could not open a browser (%v): open the address above", err)
		}
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt)
	<-stop
	s.hangup()
	time.Sleep(300 * time.Millisecond) // lets the other side know
}
