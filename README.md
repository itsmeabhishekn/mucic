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

## Auto-refresh with SideStore (free, no more weekly re-signing)

A free Apple ID signs apps for 7 days. [SideStore](https://sidestore.io) re-signs them on the iPhone itself, so no computer is needed after the first setup.

**One-time setup (Windows, with a cable):**
1. On the iPhone, install **LocalDevVPN** from the App Store. SideStore talks to the phone through it.
2. On Windows, keep iTunes installed (you already have it for Sideloadly).
3. Download **iloader** from [iloader.app](https://iloader.app) or [its GitHub releases](https://github.com/nab138/iloader/releases) (the only official sources).
4. Plug in the iPhone, open iloader, sign in with your Apple ID and choose **Install SideStore**. It also sets up the pairing file.
5. On the iPhone: Settings › General › VPN & Device Management › trust your Apple ID. Open SideStore and sign in with the same Apple ID.

**Install mucic through SideStore:**
1. In SideStore: Sources › + › paste `https://github.com/itsmeabhishekn/mucic/releases/latest/download/source.json`
2. Install mucic from that source. New builds show up as updates.
3. Note: SideStore installs its own copy of mucic, next to or instead of the Sideloadly one. Songs can be moved over in Files › On My iPhone › mucic › Music. Playlists and stats stay with the old copy.

**Daily refresh:**
- Keep LocalDevVPN connected; SideStore refreshes in the background when it can.
- For a sure thing, add a Shortcuts automation: Automation › + › Time of Day (e.g. 3 AM, daily, Run Immediately) › add LocalDevVPN's connect action if it has one, then SideStore's **Refresh All Apps** action.
- mucic shows its expiry date in Settings and reminds you a day before, as a safety net.

## Using it

- **Add music:** tap **+** in Library → *Import Songs* or *Import a Folder*. Files are copied into mucic (you can see them in *Files → On My iPhone* later).
- **Long-press a song** for Play Next, Add to Queue, Add to Playlist and Favorite. **Swipe right** on a song for Play Next / Queue.
- **Now Playing:** tap the mini player. Swipe down to close, swipe the artwork left/right to skip, tap the artwork for ambient mode. The bottom row has lyrics, sleep timer, speed, AirPlay and the queue.
- **From your computer over Wi-Fi:** Library › + › Wi-Fi Transfer, open the address it shows in your computer's browser, and drop songs on the page.
- **From your PC with a cable:** with the iPhone plugged in, open iTunes › your iPhone › File Sharing › mucic and drag songs in (or drop them into Files › On My iPhone › mucic). mucic imports them when it opens.
- **Home** opens first: continue your last song, or try the suggested ones (they change daily; 🔀 or pull down for new ones).
- **Settings** (gear in Library): accent colour, background, visualizer, equalizer, haptics, online artwork and lyrics. Settings › Library has **Find Duplicates** and **Tidy Up Song Info**.

## Roadmap

- [x] **Round 1: a working player:** import, library (songs, albums, artists, genres), search, background playback, lock screen and AirPods controls, shuffle, repeat, resume, Now Playing, mini player, playlists, queue, favorites
- [x] **Round 2: the big batch:** equalizer + presets, speed, sleep timer, visualizer (blobs / bars / waveform), themes and accent colours, album-art colours, ambient mode, gestures, haptics, lyrics (embedded, .lrc, online), edit info, delete, sorting, Open in mucic, PC drop folder, smart playlists, stats, AirPlay picker
- [x] **Multi-select and smarter lyrics:** select many songs to queue, add to a playlist, favorite or delete; better lyrics matching with prefetch
- [x] **Round 3:** gapless playback, crossfade (with albums kept gapless), volume normalization, Wi-Fi transfer from a computer
- [x] **Library clean-up:** duplicate finder (keeps the best copy, moves plays and playlists to it), tidy-up for messy titles and split albums, album info lookup online
- [x] **Expiry reminder + SideStore source:** shows when the signature runs out, reminds you a day before; SideStore can install and update mucic
- [x] **Bug sweep + lyrics sync:** a second full code review (13 fixes), and a per-song timing fix for synced lyrics that run early or late
- [x] **Home / Explore:** a Home screen that opens first, with the last played song to continue and songs to try (Try these, Because you played, On repeat, Forgotten favourites, Recently added; new picks daily or with 🔀); stats moved into Home; search shows songs first and matches file names; Albums/Artists hidden unless turned on in Settings
- [ ] **Round 4: experiments:** Home Screen widget, Live Activity / Dynamic Island

## How it's built

- `project.yml` describes the Xcode project; [XcodeGen](https://github.com/yonaskolb/XcodeGen) generates `mucic.xcodeproj` in CI.
- `.github/workflows/build.yml` builds an unsigned `mucic.ipa` on a macOS runner on every push to `main` and attaches it to a GitHub release.
- Playback uses `AVAudioEngine`, so the equalizer, crossfade and visualizer can hook into it later. The library is stored with SwiftData.
