# portal-call

Video calls between Android phones and PCs, directly from one to the other
with [portal](https://github.com/enriqueesanchz/portal): no accounts, no
server in between.

One side makes a ticket and the other scans it, or gets it as a link that
opens the app with the ticket filled in. A ticket works once, for 15 minutes.

## Build

It needs the `portal` checkout next to this one, on a branch with
`pkg/portal`.

```
make pc        # bin/portal-call (needs Go 1.26)
make apk       # the Android app, built in Docker (the image takes 4 GB)
make link      # Linux: opens portal-call: links with bin/portal-call
make install   # builds it and installs it on the phone that adb sees
```

The iPhone app has only been tried in the simulator. `make ipa` builds it on a
Mac, unsigned; GitHub Actions does it on every push and keeps it as an
artifact. To install it without paying Apple, sign it with your own Apple ID
using SideStore or the like, and renew it every 7 days.

`make image` accepts the Android SDK licences.

On a PC, `bin/portal-call` opens the call page in your browser; Chrome and
Firefox work. The app needs Android 10 or later.

## How it works

```
 Android app (Kotlin)          PC page (browser)
 camera, mic, WebRTC           camera, mic, WebRTC
        │ UDP on this machine         │
 call/ (Go, gomobile)          call/ (Go) + main.go
        └────────── portal ───────────┘
```

- **WebRTC does the media**: echo cancellation, jitter, codecs, bitrate.
- **portal does the network.** WebRTC never looks for a path: `call/` takes
  the addresses out of each SDP and puts in a single one, a UDP socket on the
  same machine. What WebRTC sends there travels as portal datagrams and comes
  out of the other side's socket. Packets that don't fit in a datagram are
  split. Those that wait over 200 ms are dropped, so that WebRTC slows down
  instead of the call lagging.
- **Messages** go over one portal stream, as JSON: `offer` and `answer` with
  an `sdp`, and `state` with whether `mic` and `camera` are on. The side that
  made the ticket sends the offer. There is only ever one: both kinds of media
  are negotiated from the start, even without a camera.
- **Links** are `https://enriqueesanchz.github.io/call/#TICKET`; the site never
  gets the ticket. Android opens them with the app if the site's
  `.well-known/assetlinks.json` has the key that signed it, which here is the
  debug key in the `portal-call-cache` Docker volume. Otherwise, and on PCs,
  a page there opens the app through a `portal-call:` link.
- **Media is encrypted twice**, by WebRTC (which can't turn it off) and by
  portal.
- On Android a foreground service keeps the call going in the background,
  without filming.
- The PC page is served on 127.0.0.1 and needs the token in its address.

## Limits

- Changing network (Wi-Fi to mobile data) ends the call. portal's
  `feat/reconnect` branch is the way to fix it.
- Two phones on mobile data often can't reach each other: there is no relay.
- No contacts or ringing: every call needs a new ticket.

## Test

STUN and the DHT run on this machine.

```
make test        # the Go core
make e2e         # a call between two headless Chromes
make e2e-phone   # calls between Chrome or Firefox and the app on a phone or
                 # emulator (make install first)
make e2e-ios     # calls between Chrome and the app in the iOS simulator, on a
                 # Mac (make ios-sim first)
```

`SHOTS=dir` saves screenshots.
