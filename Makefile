# The Android build runs inside Docker: nothing is installed on the host.
# Both need the portal checkout next to this one (see go.mod).
DOCKER := docker run --rm --init -u $(shell id -u):$(shell id -g) \
	-v $(CURDIR):/w/portal-call -v $(abspath ../portal):/w/portal:ro \
	-v portal-call-cache:/cache portal-call-dev
APK := android/app/build/outputs/apk/debug/app-debug.apk

.PHONY: all pc link image core apk install test e2e e2e-phone infra

all: pc apk

pc:
	go build -trimpath -ldflags='-s -w' -o bin/portal-call .

# Makes this Linux desktop open portal-call: links with bin/portal-call.
APPS := $(or $(XDG_DATA_HOME),$(HOME)/.local/share)/applications
link: pc
	mkdir -p $(APPS)
	printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=portal-call' \
		'Exec="$(CURDIR)/bin/portal-call" %u' 'Terminal=true' \
		'MimeType=x-scheme-handler/portal-call;' > $(APPS)/portal-call.desktop
	update-desktop-database $(APPS)
	xdg-mime default portal-call.desktop x-scheme-handler/portal-call

image:
	docker build -q -t portal-call-dev -f docker/Dockerfile docker

# ./call as an Android library. golang.org/x/mobile is only needed here.
core: image
	mkdir -p android/app/libs
	$(DOCKER) gomobile bind -trimpath -ldflags='-s -w' -target android/arm64,android/amd64 -androidapi 29 \
		-javapkg io.github.enriqueesanchz.portalcall -o android/app/libs/core.aar ./call

apk: core
	$(DOCKER) gradle --no-daemon -q -p android assembleDebug
	@ls -lh $(APK)

install: apk
	adb install -r $(APK)

# STUN and DHT on this machine, so that tests don't use the public ones.
INFRA := PORTAL_INFRA=127.0.0.1 PORTAL_STUN=127.0.0.1:3478,127.0.0.1:3479 PORTAL_DHT=127.0.0.1:6881
WITH_INFRA = ./bin/portal-infra 2>/dev/null & infra=$$!; trap "kill $$infra" EXIT; sleep 1; $(INFRA)

infra:
	go build -C ../portal -o $(CURDIR)/bin/portal-infra ./cmd/portal-infra

test: infra
	go vet ./...
	$(WITH_INFRA) go test -race -count=1 ./...

# A real call between two Chromes. Needs Node 22+ and Chrome.
e2e: infra pc
	$(WITH_INFRA) node test/browser.mjs

# Real calls between this PC and the app on a phone or emulator, in the same
# network, with Chrome and Firefox. The app must be installed (make install).
e2e-phone: infra pc
	$(WITH_INFRA) INFRA=$$(ip -4 route get 1.1.1.1 | sed -n 's/.*src \([0-9.]*\).*/\1/p') node test/phone.mjs

# The iPhone app. It needs a Mac with Xcode, Go and XcodeGen.
WEBRTC := 150.7871.10
WEBRTC_SHA := 932388d130d5ff97adcee4a03f217a66f5ed24826d498e41bf4f45875e3bd572
FRAMEWORKS := ios/Frameworks
XCODEBUILD := xcodebuild -quiet -project ios/PortalCall.xcodeproj -scheme PortalCall \
	-derivedDataPath ios/build CODE_SIGNING_ALLOWED=NO

$(FRAMEWORKS)/WebRTC.xcframework:
	mkdir -p $(FRAMEWORKS)
	curl -fsSLo $(FRAMEWORKS)/w.zip https://github.com/webrtc-sdk/Specs/releases/download/$(WEBRTC)/WebRTC.xcframework.zip
	echo '$(WEBRTC_SHA)  $(FRAMEWORKS)/w.zip' | shasum -a 256 -c
	unzip -q $(FRAMEWORKS)/w.zip 'WebRTC.xcframework/*' -d $(FRAMEWORKS)
	rm $(FRAMEWORKS)/w.zip

.PHONY: ios-project ios-sim ipa e2e-ios
ios-project: $(FRAMEWORKS)/WebRTC.xcframework
	GOBIN=$(CURDIR)/bin go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
	PATH=$(CURDIR)/bin:$$PATH gomobile bind -trimpath -ldflags='-s -w' -target ios,iossimulator -iosversion 16.0 \
		-o $(FRAMEWORKS)/Call.xcframework ./call
	xcodegen -q -s ios/project.yml

# For the simulator, installed on the booted one.
ios-sim: ios-project
	$(XCODEBUILD) -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' ARCHS=$(shell uname -m) build
	xcrun simctl install booted ios/build/Build/Products/Debug-iphonesimulator/PortalCall.app

# For a real iPhone. It is not signed: SideStore and the like do that.
ipa: ios-project
	$(XCODEBUILD) -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' build
	rm -rf ios/build/ipa && mkdir -p ios/build/ipa/Payload bin
	cp -R ios/build/Build/Products/Release-iphoneos/PortalCall.app ios/build/ipa/Payload/
	cd ios/build/ipa && zip -qr $(CURDIR)/bin/portal-call.ipa Payload

# Real calls between Chrome and the app in the simulator (make ios-sim first).
e2e-ios: infra pc
	$(WITH_INFRA) node test/ios.mjs
