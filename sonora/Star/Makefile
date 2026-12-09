# Sonora (the Star build): G4/G5, Mac OS X 10.5 only.
#
#   make              # build/Sonora.app (needs ../PlexKit and ../SonoraAudio built: make there first)
#   make run          # through tools/gui-run on the quad
#
# Milestone 1: a plain window over the shared controllers in ../Shared.
PRODUCT := Sonora
SRCS    := main.m SNAppController.m SNNowPlayingView.m SNBrowserView.m SNSheetView.m SNSage.m SNDownloads.m SNSettings.m SNCache.m SNSession.m SNPlayer.m SNArt.m
CPUS    := g4 g5
SDK     := /Developer/SDKs/MacOSX10.5.sdk
MIN_OS  := 10.5
SPARKLE_FW := ../../sparkle/build/Sparkle.framework
CFLAGS  := -std=gnu99 -I../Shared -I../PlexKit/src -I../SonoraAudio/src -fobjc-exceptions -F../../sparkle/build
BUNDLE  := build/Sonora.app
vpath %.m ../Shared

all: $(BUNDLE)

include ../../mk/ppc.mk
include ../../mk/tls.mk
include ../../mk/json.mk
include ../../mk/av.mk

LDFLAGS += ../PlexKit/build/libplexkit.a ../SonoraAudio/build/libsonoraaudio.a \
           -framework Cocoa -framework QuartzCore -framework AudioUnit -framework AudioToolbox -framework CoreAudio \
           -framework CoreServices -framework Security -F../../sparkle/build -framework Sparkle

$(foreach c,$(CPUS),$(addprefix build/$(c)/,$(OBJNAMES))): $(wildcard *.h ../Shared/*.h ../PlexKit/src/*.h ../SonoraAudio/src/*.h)
$(foreach c,$(CPUS),build/$(c)/$(PRODUCT)): ../PlexKit/build/libplexkit.a ../SonoraAudio/build/libsonoraaudio.a | $(SPARKLE_FW)
$(SPARKLE_FW):
	$(MAKE) -C ../../sparkle

../Widget/build/Sonora.wdgt: $(wildcard ../Widget/Sonora.wdgt/*) ../Widget/control/sonora-control.c
	$(MAKE) -C ../Widget

LICENSES := ../../sparkle/src/Sparkle-*/License.txt:Sparkle.txt ../../tls/src/openssl-*/LICENSE.txt:OpenSSL.txt \
            ../../tls/src/curl-*/COPYING:curl.txt ../../tls/src/zlib-*/LICENSE:zlib.txt $(JSONC_LICENSE):json-c.txt
$(BUNDLE): build/$(PRODUCT) Info.plist ../art/Sonora.icns ../art/sonora_splash_screen.jpg ../Widget/build/Sonora.wdgt
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources/Licenses $@/Contents/Frameworks
	cp Info.plist $@/Contents/Info.plist
	printf "APPLSonr" > $@/Contents/PkgInfo
	cp build/$(PRODUCT) $@/Contents/MacOS/Sonora
	strip -S $@/Contents/MacOS/Sonora      # debug info out, names kept: hang samples and crash logs read
	cp ../art/Sonora.icns $@/Contents/Resources/
	cp ../art/sonora_splash_screen.jpg $@/Contents/Resources/splash.jpg
	cp $(TLS_CACERT) $@/Contents/Resources/cacert.pem
	cp -R ../Widget/build/Sonora.wdgt $@/Contents/Resources/      # Settings > Desktop Integration installs it
	cp $(AV_DYLIBS) $@/Contents/Frameworks/
	cp -R $(SPARKLE_FW) $@/Contents/Frameworks/
	set -e; for l in $(LICENSES); do cp $${l%%:*} "$@/Contents/Resources/Licenses/$${l##*:}"; done
	cp $(AV_LICENSE) "$@/Contents/Resources/Licenses/ffmpeg (LGPL 2.1).txt"
	cp $(TOP)/LICENSE $@/Contents/Resources/Licenses/Sonora.txt
	$(TOP)/tools/check-slices $@/Contents/MacOS/Sonora $@/Contents/Frameworks/Sparkle.framework/Versions/A/Sparkle
	@du -sh $@

VERSION := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
dist: $(BUNDLE)
	rm -f build/Sonora-$(VERSION).zip
	cd build && ditto -c -k --keepParent Sonora.app Sonora-$(VERSION).zip

run: $(BUNDLE)
	$(TOP)/tools/gui-run -t 30 $(CURDIR)/$(BUNDLE)/Contents/MacOS/Sonora

clean:
	rm -rf build
.PHONY: all run clean dist
