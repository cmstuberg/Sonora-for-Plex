# The Sonora Dashboard widget (10.4 and 10.5): build/Sonora.wdgt with sonora-control
# inside it (G3 and up, 10.4 and up).
#
#   make
TOP := ../..
SDK4 := /Developer/SDKs/MacOSX10.4u.sdk

all: build/Sonora.wdgt

build/sonora-control: control/sonora-control.c
	mkdir -p build
	gcc -arch ppc -mcpu=750 -Os -mmacosx-version-min=10.4 -isysroot $(SDK4) -o $@ $< -framework CoreFoundation
	strip $@

build/Sonora.wdgt: build/sonora-control $(wildcard Sonora.wdgt/*)
	rm -rf $@
	cp -R Sonora.wdgt $@
	cp build/sonora-control $@/
	@du -sh $@

clean:
	rm -rf build
.PHONY: all clean
