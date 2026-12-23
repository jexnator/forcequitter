# Forcequitter build: SwiftPM plus the tools that ship with Xcode. No other dependencies.

APP         := Forcequitter
HELPER_ID   := ch.jexnator.forcequitter.helper
BUNDLE      := build/$(APP).app
CONTENTS    := $(BUNDLE)/Contents
WIDGETS     := $(CONTENTS)/PlugIns/$(APP)Widgets.appex
INSTALL_DIR ?= /Applications

# Architectures to build, e.g. `make ARCHS="arm64 x86_64"` for a universal app.
ARCHS       ?= $(shell uname -m)
ARCH_FLAGS  := $(foreach arch,$(ARCHS),--arch $(arch))

# Small code before fast code: the app waits for macOS far more than for its own loops, and is a
# seventh smaller for it.
RELEASE     := swift build -c release $(ARCH_FLAGS) -Xswiftc -Osize

# Signs with the first identity in the keychain and falls back to ad hoc ("-").
# Root access only works with a real identity, see README. Override with `make IDENTITY="..."`.
IDENTITY    ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk -F'"' 'NF > 2 { print $$2; exit }')
SIGN        := $(if $(IDENTITY),$(IDENTITY),-)

.PHONY: app install uninstall test test-system test-hardware assets footprint clean

## Build, bundle and sign build/Forcequitter.app
app:
	$(RELEASE) --product $(APP)
	$(RELEASE) --product $(APP)Helper
	$(RELEASE) --product $(APP)Widgets
	rm -rf $(BUNDLE)
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources $(CONTENTS)/Library/LaunchDaemons $(WIDGETS)/Contents/MacOS
	cp "$$($(RELEASE) --show-bin-path)"/{$(APP),$(APP)Helper} $(CONTENTS)/MacOS/
	cp "$$($(RELEASE) --show-bin-path)"/$(APP)Widgets $(WIDGETS)/Contents/MacOS/
	strip -x $(CONTENTS)/MacOS/* $(WIDGETS)/Contents/MacOS/*
	cp Resources/Widgets-Info.plist $(WIDGETS)/Contents/Info.plist
	cp Resources/Info.plist $(CONTENTS)/
	cp Resources/AppIcon.icns $(CONTENTS)/Resources/
	cp Resources/$(HELPER_ID).plist $(CONTENTS)/Library/LaunchDaemons/
	# What is nested is signed first. macOS only loads a widget extension that lives in the sandbox.
	codesign --force --options runtime --sign "$(SIGN)" --entitlements Resources/Widgets.entitlements $(WIDGETS)
	codesign --force --options runtime --sign "$(SIGN)" --identifier $(HELPER_ID) $(CONTENTS)/MacOS/$(APP)Helper
	codesign --force --options runtime --sign "$(SIGN)" $(BUNDLE)
	@echo "Built $(BUNDLE) for $(ARCHS), signed with: $(SIGN)"

## Copy the app to /Applications and start it. An installed copy is updated in place, so the
## approval for root access and launch at login stays with it.
install: app
	-pkill -x $(APP) && while pgrep -x $(APP) >/dev/null; do sleep 0.1; done
	ditto $(BUNDLE) "$(INSTALL_DIR)/$(APP).app"
	open "$(INSTALL_DIR)/$(APP).app" || (sleep 1 && open "$(INSTALL_DIR)/$(APP).app")

## Lift every block, turn off root access and launch at login, then remove the app
uninstall:
	-"$(INSTALL_DIR)/$(APP).app/Contents/MacOS/$(APP)" --reset
	-pkill -x $(APP)
	rm -rf "$(INSTALL_DIR)/$(APP).app"

## Unit and integration tests
test:
	swift test

## Also runs the tests that load a throwaway job into the caller's launchd session
test-system:
	FORCEQUITTER_SYSTEM_TESTS=1 swift test

## Also talks to the displays that are connected and reads the sensors. Reads only; add FORCEQUITTER_HARDWARE_WRITES=1
## to let it dip the brightness for a moment and put it back
test-hardware:
	FORCEQUITTER_HARDWARE_TESTS=1 swift test --filter "RealDisplayTests|RealSensorTests"

## Regenerate the app icon and the README screenshots from the real views
assets:
	swift build
	.build/debug/$(APP) --render build/render
	rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
	for size in 16 32 128 256 512; do \
		sips -z $$size $$size build/render/icon.png --out build/AppIcon.iconset/icon_$${size}x$${size}.png >/dev/null; \
		sips -z $$((size * 2)) $$((size * 2)) build/render/icon.png --out build/AppIcon.iconset/icon_$${size}x$${size}@2x.png >/dev/null; \
	done
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
	cp build/render/{demo.gif,menubar.png,strip-dark.png,editor-dark.png} doc/img/
	cp build/render/{apps-dark,background-light,blocked-dark,telemetry-dark,displays-mixed-dark,windows-dark,windows-places-dark,sound-light}.png doc/img/
	cp build/render/{battery-dark,fans-light,boost-on-dark,tools-active-dark,capture-dark,capture-video-dark,radar-picked-dark,radar-speed-dark}.png doc/img/
	cp build/render/{lockdown-light,storage-dark,storage-space-light,storage-apps-dark}.png doc/img/
	sips -z 256 256 build/render/icon.png --out doc/img/icon.png >/dev/null

## Measure memory, processor time and wakeups of the installed app. Takes about five minutes;
## leave the Mac alone meanwhile, the panel opens twice on screen.
footprint:
	swift tools/footprint.swift "$(INSTALL_DIR)/$(APP).app"

clean:
	rm -rf .build build
