# Sonora for Plex

A native Plex music player for PowerPC Macs. Two builds from one codebase:

| Build | Macs | What's different |
|-------|------|------------------|
| **Sonora** | G4/G5, Mac OS X 10.5 | Custom-drawn, Core Animation, OpenGL, AltiVec |
| **Sonora Classic** | G3 and up, Mac OS X 10.4+ | Native Cocoa on a dark theme, light on the CPU |

Both share the two libraries here, which build for 10.4 on every slice (g3/g4/g5):

- `PlexKit/`: the Plex Media Server client (sign-in, browsing, play queues, reporting).
  Objective-C 1, synchronous calls for worker threads. Meant to be reused by other Plex apps.
- `SonoraAudio/`: the playback engine. Gapless (sample-exact for lossless formats),
  loudness leveling from the server's analysis, a resampler kept across tracks, Core
  Audio output on its own thread. Decodes FLAC, ALAC, AAC, MP3, WavPack, WAV and AIFF
  with our LGPL ffmpeg build (`../av`).

Sonora relies on nothing but your Plex Media Server (and, only if you give it a key,
Anthropic's or OpenAI's API for Sonic Sage and the AI DJ).

## Screenshots

Sonora on a G5 with Mac OS X 10.5.

![Sonic Sage](docs/screenshots/sonic-sage.png)
**Sonic Sage:** describe what you want to hear; Claude picks the songs from your own library,
and a guest AI DJ can keep the queue going.

| | |
|---|---|
| ![Now Playing](docs/screenshots/now-playing.png) **Now Playing:** the cover, a waveform seek bar, the guest DJ | ![Home](docs/screenshots/home.png) **Home:** mixes, recently played and added |
| ![Artist Mix Builder](docs/screenshots/mix-builder.png) **Mix builder:** pick artists or albums, get a mix | ![Artist](docs/screenshots/artist.png) **An artist:** albums by year, play, shuffle, radio |

## Build and test (on the quad)

    ../av/build.sh                      # ffmpeg with the Sonora decoders
    make -C SonoraAudio test            # gapless, resampling, gain, seek: every slice
    make -C SonoraAudio bench           # decode speed (bench files: test/make-fixtures.sh --bench)
    make -C PlexKit test                # against test/fake-pms.py (made-up data)
    make -C PlexKit && make -C SonoraAudio && make -C Star   # the app: Star/build/Sonora.app

`SonoraAudio/build/sonoraplay` plays files from Terminal (`-b` decodes offline and prints
the CPU cost). Calls to Plex, and the server version each was checked on: `ENDPOINTS.md`.

## Where things are

| Part | Files | What's in it |
|------|-------|--------------|
| Engine | `SonoraAudio/src/SAEngine.c` | decode thread, ring, Core Audio render callback; gapless, crossfade (hold-back FIFO), leveling gain + peak cap, speed (`atempo` after the resampler), output device (HAL unit) |
| | `SonoraAudio/src/SADSP.c` | AltiVec scale/peak, the 10-band EQ (RBJ peaking), the look-ahead limiter |
| | `SonoraAudio/src/SADecoder.c` | ffmpeg decoding from a file still downloading (`sa_source`) |
| Plex | `PlexKit/src/PKClient.m` | server calls; `conversionForTrack:` (the music converter recipe, see `ENDPOINTS.md`) |
| | `PlexKit/src/PKAuth.m` | PIN sign-in, the Ed25519 device key |
| Shared | `Shared/SNPlayer.m` | the play queue on the server mirrored into the engine; song changes (by queue item id), reporting, local (offline) queues, previews (a second engine) |
| | `Shared/SNCache.m` | the song cache; converted songs (`setConversion:`) are separate entries, decision first |
| | `Shared/SNSession.m` | the account, the server, every library on every server (Source) |
| | `Shared/SNArt.m` | pictures from the server, disk + memory cache; never keeps cached reps |
| App (10.5) | `Star/SNAppController.m` | the window, pages (Home, Library, Search, Downloads), menus, mixes, Sonic Sage / DJs, Recently Played, the widget's state, screen saver handling, every `SonoraTest*` mode |
| | `Star/SNSettings.m` | the Settings tab (a category): pages, choices, applying settings |
| | `Star/SNBrowserView.m` | the pages: cells laid out as rectangles, pooled layers, art, the EQ sliders |
| | `Star/SNNowPlayingView.m` | Now Playing, the bar (`SNNowBar`), the waveform, glyphs, `SNCGImage`, backdrops |
| | `Star/SNSheetView.m` | in-window menus (one reused view) |
| | `Star/SNDownloads.m` | downloads kept for offline |
| | `Star/SNSage.m` | Claude / OpenAI calls for Sonic Sage and the AI DJ |
| | `Star/main.m` | the log file, the stall watchdog (samples into `~/Library/Logs/Sonora`) |
| Widget | `Widget/` | the Dashboard widget and its helper; installed from Settings |

## Testing the app

The app tests itself when a `SonoraTest*` default is set: `test/gui-test.sh MODE` (run it
through `tools/gui-run` on the quad) lists the modes: playback, a walk through every
Settings page, the screen saver, mixes, Now Playing's layout, leveling, the Player
settings, the looks, Quality / Radio / Autoplay, menus, Up Next, and the README pictures.
Each logs `TEST` lines and takes screenshots. Before waiting on a line in a log, delete
the old log (a stale one matches at once).

Logs on a user's Mac: `~/Library/Logs/Sonora/Sonora.log` (the last run in `Sonora.1.log`),
and `hang-<time>.txt` when the main thread stalls 6 s. Hand-test builds also copy them,
every 30 s, to `/Users/Shared/Sonora-handtest/logs` when that folder exists.

## Rules for the graphics (10.5, older GeForce cards)

The Cube's GeForce 6200 driver wedged (the screen saver froze; Sonora hung in
`CAViewDraw -> gldFinish -> io_connect_map_memory` or `ogl_render_layer_group ->
gldDestroyFramebuffer`) when Core Animation made and freed offscreen buffers or GL
contexts. So, everywhere in the app:

- no layer shadows (draw a shadow into a picture once, with Quartz);
- never clip a picture with `cornerRadius` (cut corners and circles into the picture on
  the CPU: `SNBrowserView cgFor:`); rounded colours without pictures are fine;
- never fade a layer that has sublayers (hide it instead);
- make layer-hosting views once and hide/reuse them (one `SNSheetView` for every menu);
- redraw only when what's shown changes; off the screen during the screen saver/sleep;
- `-[NSBitmapImageRep CGImage]` shares the rep's memory: copy it (`SNCGImage`);
- no `contentsCenter` (10.6+).

## Releasing

`release.sh --dry-run`, then `release.sh` (from the PPC-Projects root, on the quad):
tests, a clean build, the private-name scans, the Sparkle signature, the source snapshot
to the public repo, the GitHub release, the appcast, and a check that an older build
updates. Bump `Star/Info.plist` (version and build number) and write
`release/notes/<version>.html` first. The public README is `release/README.md`.

## Measured (milestone 1, engine only, decode + gain + resample to 44.1 kHz)

| Mac | 16/44.1 FLAC | 320k MP3 | 24/96 FLAC |
|-----|-------------:|---------:|-----------:|
| G5 quad 2.5 GHz, 10.5 | 0.3% | 0.5% | 1.7% |
| G4 Cube dual 1.3 GHz, 10.5 | 1.1% | 1.5% | 5.7% |
| G3 466 MHz, 10.4.11 | 3.8% | 6.0% | 18.2% |

(Share of one CPU while playing. Gapless test passes on all three.)

## Licence

MIT, Copyright (c) 2026 Chris Stuberg. ffmpeg is LGPL and ships as replaceable dylibs.
"Plex" is a trademark of Plex, Inc.; Sonora is not made or endorsed by Plex.
