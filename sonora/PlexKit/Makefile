# PlexKit: Plex Media Server client library, a fat g3/g4/g5 static library (10.4+).
#
#   make            # build/libplexkit.a  (headers: src/, or #import "PlexKit.h")
#   make test       # pktest on every slice, against test/fake-pms.py (made-up data)
#   build/plexcli   # sign in and try calls from Terminal (see tools/plexcli.m)
#
# Needs: ../../tls/build.sh, make -C ../../json-c. Apps link it with these frameworks:
#   Foundation, Security, CoreFoundation, SystemConfiguration.
LIBRARY := libplexkit.a
SRCS    := src/PKHTTP.m src/PKJSON.m src/PKItem.m src/PKClient.m src/PKKeychain.m src/PKAuth.m
CFLAGS  := -Isrc -fobjc-exceptions
PYTHON  ?= /opt/local/bin/python2.7
KIT_FRAMEWORKS := -framework Foundation -framework Security

all: build/$(LIBRARY) build/plexcli
test: pktest

include ../../mk/ppc.mk
include ../../mk/tls.mk
include ../../mk/json.mk

$(foreach c,$(CPUS),$(addprefix build/$(c)/,$(OBJNAMES))): $(wildcard src/*.h)

build/%/pktest: test/pktest.m build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ $< build/$*/$(LIBRARY) $(LDFLAGS) $(KIT_FRAMEWORKS)
pktest: $(foreach c,$(CPUS),build/$(c)/pktest)
	$(if $(filter g3,$(CPUS)),../../tools/check-slices build/g3/pktest)
	@set -e; for c in $(CPUS); do echo "[$$c]"; build/$$c/pktest $(PYTHON) $$(pwd)/test/fake-pms.py; done

build/%/plexcli: tools/plexcli.m build/%/$(LIBRARY)
	$(CC) $(COMMON) $(CPUFLAGS_$*) -O2 $(WARN) $(CFLAGS) -o $@ $< build/$*/$(LIBRARY) $(LDFLAGS) $(KIT_FRAMEWORKS)
build/plexcli: $(foreach c,$(CPUS),build/$(c)/plexcli)
	lipo -create $^ -output $@
	../../tools/check-slices $@

clean:
	rm -rf build
.PHONY: all test pktest clean
