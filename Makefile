APP := dist/Inkglow.app
BIN := $(APP)/Contents/MacOS/Inkglow
ARCH := $(shell uname -m)
# A real identity keeps the Screen Recording grant across rebuilds; "-" is ad hoc.
SIGN ?= -

.PHONY: app test install clean
app: $(BIN)

$(BIN): $(wildcard Sources/Inkglow/*.swift) scripts/Info.plist
	mkdir -p $(APP)/Contents/MacOS
	cp scripts/Info.plist $(APP)/Contents/Info.plist
	swiftc -O -swift-version 5 -target $(ARCH)-apple-macos13.0 Sources/Inkglow/*.swift -o $(BIN)
	codesign --force --sign "$(SIGN)" $(APP)

test: app
	$(BIN) --self-test

install: app
	rm -rf /Applications/Inkglow.app
	cp -R $(APP) /Applications/

clean:
	rm -rf dist .build
