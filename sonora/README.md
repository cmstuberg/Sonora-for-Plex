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

`SonoraAudio/build/sonoraplay` plays files from Terminal (`-b` decodes offline and prints
the CPU cost). Calls to Plex, and the server version each was checked on: `ENDPOINTS.md`.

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
