# SonoraAudio: Sonora's playback engine, a fat g3/g4/g5 static library (10.4+).
# Shared by Sonora (Star, 10.5) and Sonora Classic (10.4); see ../README.md.
#
#   make              # build/libsonoraaudio.a + build/sonoraplay
#   make test         # gaplesstest on every slice, against test/fixtures
#   make bench        # decode speed of each slice (bench files: see BENCH_FILES below)
#
# Needs: ../../av/build.sh (ffmpeg with the Sonora decoders).
LIBRARY := libsonoraaudio.a
SRCS    := src/SARing.c src/SADecoder.c src/SADSP.c src/SAEngine.c
CFLAGS  := -Isrc -std=gnu99
FRAMEWORKS := -framework AudioUnit -framework AudioToolbox -framework CoreAudio -framework CoreServices

all: build/$(LIBRARY) build/sonoraplay
test: gaplesstest

include ../../mk/ppc.mk
include ../../mk/av.mk

AVRUN := DYLD_FALLBACK_LIBRARY_PATH=$(AV_DIST)/Frameworks

$(foreach c,$(CPUS),$(addprefix build/$(c)/,$(OBJNAMES))): $(wildcard src/*.h)

build/%/sonoraplay: tools/sonoraplay.c build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ $< build/$*/$(LIBRARY) $(LDFLAGS) $(FRAMEWORKS)
build/sonoraplay: $(foreach c,$(CPUS),build/$(c)/sonoraplay)
	lipo -create $^ -output $@
	../../tools/check-slices $@

build/%/gaplesstest: test/gaplesstest.c build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ $< build/$*/$(LIBRARY) $(LDFLAGS) $(FRAMEWORKS)
gaplesstest: $(foreach c,$(CPUS),build/$(c)/gaplesstest)
	$(if $(filter g3,$(CPUS)),../../tools/check-slices build/g3/gaplesstest)
	@set -e; for c in $(CPUS); do echo "[$$c]"; $(AVRUN) build/$$c/gaplesstest test/fixtures; done

# Offline decode speed per slice, output at 44.1 kHz like a typical Mac: 16/44.1 FLAC,
# 320k MP3, and 24/96 FLAC (decode + resample). Files: test/make-fixtures.sh --bench.
BENCH_FILES := bench-16-44.flac bench-320.mp3 bench-24-96.flac
bench: $(foreach c,$(CPUS),build/$(c)/sonoraplay)
	@for c in $(CPUS); do for f in $(BENCH_FILES); do \
	  printf "[%s] %-18s " $$c $$f; $(AVRUN) build/$$c/sonoraplay -n -r 44100 -b test/fixtures/$$f | tail -1; \
	done; done

clean:
	rm -rf build
.PHONY: all test gaplesstest bench clean
