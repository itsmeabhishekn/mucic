# mucic

*your music, quietly.*

A dark, minimal music player for iPhone, written in SwiftUI. It plays your own audio files (MP3, M4A, FLAC, WAV, AIFF…), works fully offline and is built without a Mac: GitHub Actions compiles it, and Sideloadly installs it.

## Install on your iPhone (Windows)

1. **Get the app file.** Open the [latest release](../../releases/latest) and download `mucic.ipa`.
2. **Install Sideloadly** from sideloadly.io, and iTunes / Apple Devices from Apple (not the Microsoft Store version) so Windows can talk to your iPhone.
3. Plug in your iPhone, unlock it, and tap **Trust** if asked.
4. In Sideloadly: drag `mucic.ipa` in, pick your iPhone, type your Apple ID, press **Start**. A free Apple ID is fine.
5. On the iPhone: **Settings → Privacy & Security → Developer Mode → On** (the phone restarts), then **Settings → General → VPN & Device Management →** your Apple ID **→ Trust**.

### Every 7 days

With a free Apple ID the app stops opening after 7 days. Run Sideloadly again with the same `.ipa` (or a newer one). Your songs, playlists and favorites stay.

## Using it

- **Add music:** tap **+** in Library → *Import Songs* or *Import a Folder*. Files are copied into mucic (you can see them in *Files → On My iPhone* later).
- **Long-press a song** for Play Next, Add to Queue, Add to Playlist and Favorite. **Swipe right** on a song for Play Next / Queue.
- **Now Playing:** tap the mini player. Swipe down to close, swipe the artwork left/right to skip, tap the artwork for ambient mode. The bottom row has lyrics, sleep timer, speed, AirPlay and the queue.
- **From your computer over Wi-Fi:** Library › + › Wi-Fi Transfer, open the address it shows in your computer's browser, and drop songs on the page.
- **From your PC with a cable:** with the iPhone plugged in, open iTunes › your iPhone › File Sharing › mucic and drag songs in (or drop them into Files › On My iPhone › mucic). mucic imports them when it opens.
- **Settings** (gear in Library): accent colour, background, visualizer, equalizer, haptics, online artwork and lyrics. Settings › Library has **Find Duplicates** and **Tidy Up Song Info**.

## Roadmap

- [x] **Round 1: a working player:** import, library (songs, albums, artists, genres), search, background playback, lock screen and AirPods controls, shuffle, repeat, resume, Now Playing, mini player, playlists, queue, favorites
- [x] **Round 2: the big batch:** equalizer + presets, speed, sleep timer, visualizer (blobs / bars / waveform), themes and accent colours, album-art colours, ambient mode, gestures, haptics, lyrics (embedded, .lrc, online), edit info, delete, sorting, Open in mucic, PC drop folder, smart playlists, stats, AirPlay picker
- [x] **Multi-select and smarter lyrics:** select many songs to queue, add to a playlist, favorite or delete; better lyrics matching with prefetch
- [x] **Round 3:** gapless playback, crossfade (with albums kept gapless), volume normalization, Wi-Fi transfer from a computer
- [x] **Library clean-up:** duplicate finder (keeps the best copy, moves plays and playlists to it), tidy-up for messy titles and split albums, album info lookup online
- [ ] **Round 4: experiments:** Home Screen widget, Live Activity / Dynamic Island

## How it's built

- `project.yml` describes the Xcode project; [XcodeGen](https://github.com/yonaskolb/XcodeGen) generates `mucic.xcodeproj` in CI.
- `.github/workflows/build.yml` builds an unsigned `mucic.ipa` on a macOS runner on every push to `main` and attaches it to a GitHub release.
- Playback uses `AVAudioEngine`, so the equalizer, crossfade and visualizer can hook into it later. The library is stored with SwiftData.
