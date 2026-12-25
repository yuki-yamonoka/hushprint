# denoiseprint + Hushprint - build
#   make            command-line tool, native build (Linux or macOS)
#   make universal  macOS universal2 command-line tool (arm64 + x86_64), needs Xcode command line tools
#   make app        macOS universal2 app build/Hushprint.app (needs Xcode command line tools)
#                   VERSION=x.y.z BUILD=n set its version (BUILD: the commit count, as Neutron does)
CC ?= cc
# no fused multiply-add, so arm64 and x86_64 compute the same numbers
CFLAGS ?= -O2 -Wall -Wextra -std=c99 -D_DEFAULT_SOURCE -ffp-contract=off
CORE = src/dp_core.c src/audio_io.c
SRC = src/denoiseprint.c $(CORE)
HDR = src/audio_io.h src/dp_core.h src/tuning.h
UNAME := $(shell uname -s)
ifeq ($(UNAME),Darwin)
LIBS = -framework AudioToolbox -framework CoreFoundation
else
LIBS = -lm
endif
APP = build/Hushprint.app
APPSRC = app/main.m app/HPViews.m app/HPPlayer.m
VERSION ?= 1.0.1
# The source moved into this repo on 2026-12-25 with one commit (history is in the private denoiseprint
# archive) after build 3 was published, so the commit count is offset by 2 to stay above it.
BUILD ?= $(shell n=$$(git rev-list --count HEAD 2>/dev/null) && echo $$((n + 2)))
# Sparkle, the update framework Neutron uses (same release and archive SwiftPM fetches for it)
SPARKLE_VERSION = 2.10.0
SPARKLE_SHA256 = 17e28312b8e18ab7cdbbe09a6fb28cc55a5479ec6c371dbc07cdecd2a14fd959
SPARKLE = build/sparkle-$(SPARKLE_VERSION)
SPARKLE_FW = $(SPARKLE)/Sparkle.xcframework/macos-arm64_x86_64
# Sparkle 2.10 needs macOS 12
APP_MIN = 12.0

denoiseprint: $(SRC) $(HDR)
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LIBS)

universal: $(SRC) $(HDR)
	mkdir -p build
	clang $(CFLAGS) -arch arm64 -mmacosx-version-min=11.0 -o build/denoiseprint-arm64 $(SRC) $(LIBS)
	clang $(CFLAGS) -arch x86_64 -mmacosx-version-min=10.13 -o build/denoiseprint-x86_64 $(SRC) $(LIBS)
	lipo -create -output build/denoiseprint build/denoiseprint-arm64 build/denoiseprint-x86_64
	lipo -info build/denoiseprint

$(SPARKLE)/bin/generate_appcast:
	rm -rf $(SPARKLE) && mkdir -p $(SPARKLE)
	curl -fsSL -o $(SPARKLE)/sparkle.zip https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-for-Swift-Package-Manager.zip
	echo "$(SPARKLE_SHA256)  $(SPARKLE)/sparkle.zip" | shasum -a 256 -c -
	ditto -x -k $(SPARKLE)/sparkle.zip $(SPARKLE)
sparkle: $(SPARKLE)/bin/generate_appcast

app: $(APPSRC) $(CORE) $(HDR) app/Info.plist app/icon-1024.png sparkle
	[ -n "$(BUILD)" ] || { echo "set BUILD=<n>"; exit 1; }
	rm -rf $(APP) build/obj && mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources $(APP)/Contents/Frameworks build/obj
	for a in arm64 x86_64; do \
	  m=$(APP_MIN); \
	  clang $(CFLAGS) -arch $$a -mmacosx-version-min=$$m -c src/dp_core.c -o build/obj/dp_core-$$a.o && \
	  clang $(CFLAGS) -arch $$a -mmacosx-version-min=$$m -c src/audio_io.c -o build/obj/audio_io-$$a.o && \
	  clang -O2 -Wall -fobjc-arc -ffp-contract=off -arch $$a -mmacosx-version-min=$$m -Isrc -Iapp $(APPSRC) build/obj/dp_core-$$a.o build/obj/audio_io-$$a.o \
	    -F$(SPARKLE_FW) -framework Sparkle -Wl,-rpath,@executable_path/../Frameworks \
	    -framework Cocoa -framework UniformTypeIdentifiers -framework AVFoundation -framework AudioToolbox -framework CoreFoundation -o build/obj/Hushprint-$$a || exit 1; \
	done
	lipo -create -output $(APP)/Contents/MacOS/Hushprint build/obj/Hushprint-arm64 build/obj/Hushprint-x86_64
	ditto $(SPARKLE_FW)/Sparkle.framework $(APP)/Contents/Frameworks/Sparkle.framework
	cp app/Info.plist $(APP)/Contents/Info.plist
	plutil -replace CFBundleShortVersionString -string $(VERSION) $(APP)/Contents/Info.plist
	plutil -replace CFBundleVersion -string $(BUILD) $(APP)/Contents/Info.plist
	printf 'APPL????' > $(APP)/Contents/PkgInfo
	mkdir -p build/Hushprint.iconset
	for s in 16 32 128 256 512; do \
	  sips -z $$s $$s app/icon-1024.png --out build/Hushprint.iconset/icon_$${s}x$${s}.png >/dev/null; \
	  d=$$((s*2)); sips -z $$d $$d app/icon-1024.png --out build/Hushprint.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns -o $(APP)/Contents/Resources/Hushprint.icns build/Hushprint.iconset
	lipo -info $(APP)/Contents/MacOS/Hushprint

clean:
	rm -rf denoiseprint build/denoiseprint* build/obj build/Hushprint.app build/Hushprint.iconset
.PHONY: universal app sparkle clean
print-sparkle:
	@echo $(SPARKLE)
