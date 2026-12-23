APP := dist/Owlshade.app
BIN := $(APP)/Contents/MacOS/Owlshade
ARCH := $(shell uname -m)
RESULTS := $(CURDIR)/dist/ui-test

.PHONY: app test ui-test real-sites install clean
app: $(BIN)

$(BIN): $(wildcard Sources/Owlshade/*.swift scripts/*)
	mkdir -p $(APP)/Contents/MacOS
	mkdir -p $(APP)/Contents/Resources
	cp scripts/Info.plist $(APP)/Contents/Info.plist
	cp scripts/AppIcon.icns $(APP)/Contents/Resources/
	swiftc -O -swift-version 5 -target $(ARCH)-apple-macos13.0 Sources/Owlshade/*.swift -o $(BIN)
	scripts/sign.sh $(APP)

# Runs the shader on imitation screens in memory.
test: app
	$(BIN) --self-test

# Clicks through the real app off-screen. Nothing appears on the display.
ui-test: test
	scripts/ui-test.sh $(CURDIR)/$(BIN) $(RESULTS)

# Pictures of real websites, before and after, in dist/real-sites.
real-sites: app
	scripts/real-sites.sh $(CURDIR)/$(BIN) $(CURDIR)/dist/real-sites

install: app
	rm -rf /Applications/Owlshade.app
	cp -R $(APP) /Applications/

clean:
	rm -rf dist .build
