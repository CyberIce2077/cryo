# Spotlight skips folders ending in .noindex, so only the installed app shows up in search.
APP := build.noindex/Cryo.app
BIN := $(APP)/Contents/MacOS/Cryo
VERSION := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
ZIP := build.noindex/Cryo-$(VERSION).zip
ID := io.github.cyberice2077.cryo
KC := $(HOME)/Library/Keychains/cryo-signing.keychain-db
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

# macOS ties permissions to the signature. Ad-hoc ("-") changes every build, so `make cert` once
# creates a local "Cryo Developer" identity that keeps the Microphone and System Audio grants across rebuilds.
ifneq ($(wildcard $(KC)),)
SIGN ?= Cryo Developer
endif
SIGN ?= -

# Built with SwiftPM for its one dependency (FluidAudio), then wrapped into an app bundle.
# Tracks the binary, not the bundle folder: the folder's timestamp never changes, so make would rebuild every time.
$(BIN): Package.swift Sources/Cryo/*.swift Info.plist Resources/AppIcon.icns Resources/SKILL.md $(wildcard $(KC))
	swift build -c release --arch arm64
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp "$$(swift build -c release --arch arm64 --show-bin-path)/Cryo" $(BIN)
	@# SwiftPM stamps the binary as built with the 14.2 SDK, which makes macOS draw it in an old compatibility style
	@# (invisible card borders and buttons in dark mode). Stamp the SDK it was really built with, like a swiftc build.
	vtool -set-build-version macos 14.2 $$(xcrun --show-sdk-version) -replace -output $(BIN) $(BIN)
	cp Info.plist $(APP)/Contents/
	cp Resources/AppIcon.icns Resources/SKILL.md $(APP)/Contents/Resources/
	@[ "$(SIGN)" != "Cryo Developer" ] || security unlock-keychain -p cryo $(KC)
	codesign --force --sign "$(SIGN)" $(if $(filter Cryo,$(SIGN)),--keychain $(KC)) $(APP)
	@# Keep the build copy out of macOS's app registry, so `open -a Cryo` and Spotlight always find the installed app.
	-@$(LSREGISTER) -u $(APP) 2>/dev/null

# Permissions survive as long as the signature's requirement stays the same; reset them only when it changes.
install: $(BIN)
	-pkill -x Cryo
	@old=$$(codesign -d -r- /Applications/Cryo.app 2>&1 | grep designated); \
	new=$$(codesign -d -r- $(APP) 2>&1 | grep designated); \
	if [ "$$old" != "$$new" ]; then \
		tccutil reset Microphone $(ID); tccutil reset AudioCapture $(ID); \
	fi; true
	rm -rf /Applications/Cryo.app
	cp -R $(APP) /Applications/
	open /Applications/Cryo.app

# The zip the Homebrew cask downloads. Every release must carry the same signature, or users lose their permissions.
release: $(BIN)
	@[ "$(SIGN)" = "Cryo Developer" ] || { echo "Releases need the Cryo Developer identity: run make cert first."; exit 1; }
	rm -f build.noindex/Cryo-*.zip # GitHub keeps the old ones
	ditto -c -k --keepParent $(APP) $(ZIP)
	@shasum -a 256 $(ZIP)

cert:
	@[ ! -e $(KC) ] || { echo "Signing identity already set up."; exit 0; }; \
	d=$$(mktemp -d); trap 'rm -rf $$d' EXIT; \
	openssl req -x509 -newkey rsa:2048 -nodes -keyout $$d/k.pem -out $$d/c.pem -days 3650 -subj "/CN=Cryo Developer" \
		-addext "extendedKeyUsage=codeSigning" -addext "keyUsage=critical,digitalSignature" 2>/dev/null && \
	openssl pkcs12 -export -inkey $$d/k.pem -in $$d/c.pem -out $$d/f.p12 -passout pass:cryo -name "Cryo Developer" \
		-keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 && \
	security create-keychain -p cryo $(KC) && security set-keychain-settings $(KC) && \
	security import $$d/f.p12 -k $(KC) -P cryo -T /usr/bin/codesign >/dev/null && \
	security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k cryo $(KC) >/dev/null && \
	echo "Created the Cryo Developer signing identity."

# The parts that need no audio or models: transcript assembly, the meetings folder, the MCP tools, the transcript view.
check:
	mkdir -p build.noindex
	swiftc -swift-version 5 -target arm64-apple-macos14.2 $(addprefix Sources/Cryo/,Transcript.swift Meetings.swift MCP.swift Browser.swift UI.swift Index.swift Jobs.swift Player.swift Agents.swift Mic.swift CallWatch.swift) Tests/main.swift -o build.noindex/check
	build.noindex/check

clean:
	rm -rf build.noindex .build

.PHONY: install release cert check clean
