# Plex endpoints Sonora uses

Each row: what Sonora calls, what for, where it comes from, and the Plex Media Server
version it was checked on. **Official** = Plex's PMS API docs (developer.plex.tv/pms,
spec 1.2.5). **Captured** = seen in Plexamp 4.50/4.75 (macOS) requests to a real server
(from the server's own debug log) and mirrored. Captured calls can change with any PMS or
Plexamp release: re-check after updates.

No tokens, server ids, station ids or library names go in this file. `{machine}` is the
server's machineIdentifier, `{section}` a music library's key.

Capture: 2026-12-05, PMS 1.43.5.11079, Plexamp desktop on macOS, ~1,100 requests in 22
minutes. Plexamp sends `includeFields=thumbBlurHash` on nearly everything and
`excludeFields=summary` on lists; both are left out of the rows below.

## Playback (milestone 1)

| Call | Purpose | Source |
|------|---------|--------|
| `GET /identity` | machine id, version (no token) | Official, checked |
| `GET /`, `GET /media/providers?includePreferences=1` | server features, music provider | Captured |
| `POST /playQueues?type=audio&includeLoudnessRamps=1&shuffle=0\|1&uri=…` | new queue. **`includeLoudnessRamps=1` makes the server add each track's loudness analysis** | Captured |
| uri `server://{machine}/com.plexapp.plugins.library/library/metadata/{album}/children` | play an album | Captured |
| uri `…/library/metadata/{id},{id},…` (+ `playlistID=`) | play a list of tracks | Captured |
| uri `…/library/sections/{section}/all?artist.id={id}&or=1&album.id=…&type=10` | shuffle an artist | Captured |
| `GET /playQueues/{id}?includeLoudnessRamps=1&center={itemID}&window=30` | the queue around the playing item | Captured |
| `PUT /playQueues/{id}?uri=…&next=1` | play next | Captured |
| `PUT /playQueues/{id}?uri=…&after={itemID}` | insert after an item (Guest DJ uses this) | Captured |
| `DELETE /playQueues/{id}/items/{itemID}`, `DELETE /playQueues/{id}/items` | remove one, clear | Captured |
| `GET /library/parts/{part}/{changestamp}/file.{ext}` | the original file (flac, mp3, m4a, aiff seen) | Captured |
| `GET /:/timeline?ratingKey=&key=&state=&time=&duration=&playQueueItemID=&playQueueID=&playQueueVersion=&containerKey=/playQueues/{id}&hasMDE=1` | now playing; states `buffering`, `playing`, `paused`, `stopped`. **GET, not POST.** The server counts plays from these; Plexamp never calls `/:/scrobble` | Captured |
| `PUT /:/rate?key={id}&identifier=com.plexapp.plugins.library&rating=0..10` | rating (stars x 2) | Captured; `rating=-1` clears it (checked 2026-12-05) |
| `GET /library/streams/{stream}/levels?subsample=128` | loudness curve (Plexamp's waveform seek bar) | Official + captured |
| `GET /photo/:/transcode?url=&width=&height=&minSize=1&upscale=1` | cover art | Official + captured |
| Audio Stream attributes with `includeLoudnessRamps=1`: `gain`, `albumGain` (dB), `peak`, `albumPeak` (linear), `albumRange`, `loudness` (LUFS), `lra`, `startRamp`, `endRamp` (`"dB time;dB time;…"`), all sent as strings | leveling, Sweet Fades | Checked on PMS 1.43.5.11079, 2026-12-05 |

## Sign-in and servers

| Call | Purpose | Source |
|------|---------|--------|
| `POST clients.plex.tv/api/v2/pins` (JSON `{jwk, strong:true}`), then `GET …/pins/{id}?deviceJWT=…` **no faster than every 5 s** (plex.tv answers 429 to 2 s polling) | sign-in with an Ed25519 device key | Official, checked 2026-12-05 |
| `GET clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1` | servers; **use each server's `accessToken` for PMS calls**: PMS 1.43.5 answers 401 to the plex.tv JWT itself | Official + checked |
| Lyrics Stream on the track: `streamType 4`, `codec lrc`, `timed 1`, `key /library/streams/{id}` | synced lyrics | Checked 2026-12-05 |

## Browsing (milestones 1-2)

| Call | Purpose | Source |
|------|---------|--------|
| `GET /library/sections/{section}/all?type=8\|9\|10&sort=…` (+ `X-Plex-Container-Start/Size`) | artists, albums, tracks. Filters seen: `artist.id=`, `album.id=`, `genre=`, `studio=`, `year>=&year<=`, `track.userRating>=1`, `viewCount>=1`, `group=guid`, `sort=addedAt:desc\|lastViewedAt:desc\|random\|userRating:desc`, `subformat=Soundtrack` | Captured |
| `GET /library/sections/{section}/firstCharacter?type=8` | A-Z jump bar | Captured |
| `GET /library/sections/{section}/genre\|mood\|style\|studio?type=8\|9`, `…/folder?parent=-1` | browse by tag, folders | Captured |
| `GET /library/metadata/{id}?includeStations=1&includeRelated=1&includeRelatedCount=25&includePopularLeaves=1&includeConcerts=1&includeExternalMetadata=1&asyncAugmentMetadata=1&augmentCount=4&includeFields=musicAnalysis&excludeElements=Similar` | artist/album page (stations, related, popular tracks) | Captured |
| `GET /library/metadata/augmentations/{n}?wait=1` | the async part of the page above | Captured |
| `GET /library/metadata/{id}/children` | albums of an artist, tracks of an album | Captured |
| `GET /library/metadata/{id},{id},…?checkFiles=1` | several items at once | Captured |
| `GET /status/sessions/history/all?metadataItemID={id}&sort=viewedAt:desc&accountID=1` | play history of an item | Captured |
| `GET /hubs/sections/{section}?count=6&includeStations=1&includeStationDirectories=1&includeMyMixes=1&includeAnniversaryReleases=1&includeLibraryPlaylists=1&includeExternalMetadata=1&excludeElements=Similar,Mood` | Home | Captured |
| `GET /hubs/sections/{section}/popular?monthsAgo=N` | popular hub | Captured |
| `GET /hubs/search?query=&limit=11&includeCollections=1&contentDirectoryID={section}` | search (as you type) | Captured |
| `GET /playlists/all?type=15&playlistType=audio&sectionID={section}&sort=lastViewedAt:desc`, `GET /playlists?type=15&playlistType=audio&smart=0&readOnly=0` | playlists; the second is "add to playlist" targets | Captured |
| `GET /:/eventsource/notifications?filters=timeline\|playing` | live updates | Captured |

## Radios, mixes, sonic (milestones 3-4)

| Call | Feature | Source |
|------|---------|--------|
| queue uri `…/library/metadata/{id}/station/{uuid}?type=10&includeSharedContent=1&maxDegreesOfSeparation=-1` | artist radio, track radio (the station key comes from `includeStations=1` on the item) | Captured |
| queue uri `…/library/sections/{section}/stations/{n}?includeSharedContent=1&maxDegreesOfSeparation=-1` | library stations on Home | Captured |
| `GET /library/metadata/{id}/nearest?limit=12&maxDistance=0.2` (tracks: `limit=50&maxDistance=0.25&excludeGrandparentID={artist}&sort=distance`) | sonically similar | Official + captured |
| `GET /library/metadata/{id}/similar` | similar artists/albums | Official + captured |
| queue uri `library://abc/directory/` + escaped `/library/sections/{section}/all?album.id=a,b,c` (or `artist.id=`), `shuffle=1` | Mix Builder: the picker offers `nearest` results, the mix is a filter of the picks | Captured |
| `GET /library/sections/{section}/computePath?startID=&endID=`, then a queue of the returned track ids | Sonic Adventure | Official + captured |
| a station queue, then `PUT /playQueues/{id}?uri=…/metadata/{a},{b}&after={itemID}` every few minutes | Guest DJ: the DJ choices are made in the client and inserted in pairs | Captured (choice logic to work out) |
| `GET /library/all/top?type=8\|9\|10&librarySectionID={section}&viewedAt>=…[&viewedAt<=…]&limit=12\|26&accountID=1` | Aural Fixations: most-played artists/albums/tracks over a time window | Captured |

## Lyrics (milestone 5)

| Call | Purpose | Source |
|------|---------|--------|
| `GET /library/streams/{stream}?format=xml&includeInlineAttribution=1` | lyrics (the track's lyric Stream, streamType 4) | Captured |

## Not sent by Plexamp

Loudness Leveling on/off makes no request: leveling is client-side.
