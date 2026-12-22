module github.com/enriqueesanchz/portal-call

go 1.26.0

require (
	github.com/enriqueesanchz/portal v0.0.0
	rsc.io/qr v0.2.0
)

require (
	github.com/quic-go/quic-go v0.66.0 // indirect
	golang.org/x/crypto v0.61.0 // indirect
	golang.org/x/mobile v0.0.0-20261210021432-8278c22f72ca // indirect
	golang.org/x/mod v0.44.0 // indirect
	golang.org/x/net v0.65.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/sys v0.51.0 // indirect
	golang.org/x/tools v0.54.0 // indirect
)

// pkg/portal is not published yet: use the checkout next to this one.
replace github.com/enriqueesanchz/portal => ../portal

tool golang.org/x/mobile/cmd/gobind
