# Sonora for Plex

A native music player for your [Plex Media Server](https://www.plex.tv), made for PowerPC
G4 and G5 Macs running Mac OS X 10.5. In the spirit of Plexamp, for the Macs Plexamp
never ran on: your whole music library, played gaplessly, with the AI DJ Plex retired.

![Sonic Sage](sonora/docs/screenshots/sonic-sage.png)

**Sonic Sage:** describe what you want to hear ("upbeat pop punk for a summer road trip")
and Claude picks the songs from your own library. Guest DJs (and an AI DJ) can keep the
queue going between songs, with a line about what's coming up.

| | |
|---|---|
| ![Now Playing](sonora/docs/screenshots/now-playing.png) **Now Playing:** the cover, a waveform seek bar, the queue and related tracks | ![Home](sonora/docs/screenshots/home.png) **Home:** mixes for you, what you played and added lately |
| ![Artist Mix Builder](sonora/docs/screenshots/mix-builder.png) **Mix builders:** pick artists or albums, get a mix | ![Artist](sonora/docs/screenshots/artist.png) **Artists and albums:** play, shuffle, radio, popular tracks |

- **Playback:** gapless (sample-exact for lossless files), crossfades and Sweet Fades,
  loudness leveling from your server's analysis, a ten-band equalizer with presets, and
  your choice of audio output. FLAC, ALAC, AAC, MP3, WavPack, WAV and AIFF, decoded on
  the Mac (AltiVec where it helps).
- **Browse:** Home, Library (grids or lists, zoom, sort, filters, an A-Z rail), Search,
  styles, moods and decades, playlists, stations and radios.
- **Explore:** Sonic Sage, Sonic Adventure (a sonic path between songs you pick), artist
  and album mix builders, guest DJs.
- **Downloads:** albums, artists and playlists kept on the Mac, played offline when your
  server is out of reach.
- **Dashboard widget:** what's playing and its cover, play/pause and skip; install it from
  Settings > Experience > Desktop Integration.
- **Every music library** on every server your account reaches, your own and shared ones.
- **Updates** itself through Sparkle (Sonora > Check for Updates...).

A one-button mouse is enough: every list has a scroll bar you can drag, and a click on
the dots opens each item's menu.

## Download

Get the latest `Sonora-<version>.zip` from
**[Releases](https://github.com/cmstuberg/Sonora-for-Plex/releases/latest)**, unzip it and
drag Sonora to Applications.

Needs a G4 or G5 Mac with Mac OS X 10.5, a Plex account, and a Plex Media Server with a
music library (recent servers; sonic features need the server's sonic analysis). A
G3 / Mac OS X 10.4 version is planned.

## Setting up

1. Open Sonora. It shows a code and a link: open the link on any computer or phone, sign
   in to Plex there and approve the code. Sonora then finds your server by itself.
2. For Sonic Sage and the AI DJ: Settings > Sonic Sage & AI DJ. Paste a Claude API key
   (from console.anthropic.com) or an OpenAI one, or put it in
   `~/Library/Application Support/Sonora/claude-api-key.txt`. Each question costs a fraction
   of a cent to a few cents depending on the model, billed to your key's account; the
   settings page shows the guess and the real cost of the last one.

## Privacy

Sonora talks to your Plex server, to plex.tv (signing in, finding servers) and, only when
you ask Sonic Sage or a DJ, to Anthropic or OpenAI with your request and the names of
your most played artists. No analytics, nothing else. Logs stay on your Mac in
`~/Library/Logs/Sonora`.

## Building

On a PowerPC Mac with Xcode 3.1 (10.5 SDK) and MacPorts' Perl and Python:

    av/build.sh                       # ffmpeg with Sonora's decoders (LGPL)
    tls/build.sh && make -C json-c && make -C sparkle
    make -C sonora/PlexKit && make -C sonora/SonoraAudio
    make -C sonora/Star dist          # sonora/Star/build/Sonora-<version>.zip

`make -C sonora/SonoraAudio test` checks gapless joins, resampling, gain and the
equalizer on every slice. See `sonora/README.md` for the parts.

## Licence

Sonora is MIT-licensed (`LICENSE`). It links FFmpeg (LGPL 2.1, as separate libraries
inside the app), curl, OpenSSL, zlib, json-c and Sparkle; their licences are in the app
under Contents/Resources/Licenses. Plex and Plexamp are trademarks of Plex, Inc.; Sonora
isn't made or endorsed by Plex.
