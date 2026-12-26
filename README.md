<p align="center"><img src="docs/logo.png" width="128" alt="OpenEncore logo"></p>
<h1 align="center">OpenEncore</h1>
<p align="center">An open source music player for iPhone that plays the music you own.</p>

<p align="center">
  <img src="docs/home.png" width="24%" alt="Home">
  <img src="docs/player.png" width="24%" alt="Now playing">
  <img src="docs/sound.png" width="24%" alt="Fades and other sound settings">
  <img src="docs/appearance.png" width="24%" alt="Appearance settings">
</p>

No account, no ads, no analytics, no server, and no internet connection. Your library, playlists, history and settings stay in a database on the phone. You add the music; none is included.

- **Rust** (`rust/openencore-core`): library, search, metadata, queue, recommendations
- **Swift** (`App`, `Packages/OpenEncoreAudio`): SwiftUI interface, audio engine
- **UniFFI + XCFramework** (`Packages/OpenEncoreCore`): the bridge between them

## What you need

- A Mac with Apple silicon and Xcode. Built and tested with Xcode 27.3.
- An iPhone on **iOS 26.1 or later**, and a cable for the first install.
- An Apple account. A free one works, but apps signed with it **stop opening after 7 days** until you run them from Xcode again. Your library is kept. A paid Apple Developer membership extends that to a year.

You don't need Rust to build the app. The compiled core is in `Packages/OpenEncoreCore`; if you'd rather compile it yourself, see [Change the Rust core](#change-the-rust-core).

## Install it on your iPhone

These steps build the app yourself. A ready-made `OpenEncore.ipa` is under [Releases](../../releases); it is unsigned, so it needs a sideloading app that signs it with your own Apple account.

1. Download the project with **Code → Download ZIP** and unzip it, or clone it. Open `App/OpenEncore.xcodeproj` in Xcode.
2. **Xcode → Settings → Apple Accounts**: add your Apple account if it isn't listed.
3. In the left sidebar click the blue **OpenEncore** project, choose the **OpenEncore** target, then **Signing & Capabilities**. Keep *Automatically manage signing* on and pick your name under **Team**. The bundle identifier includes your team ID, so it won't clash with anyone else's.
4. Connect the iPhone, unlock it, and tap **Trust** if asked.
5. On the iPhone: **Settings → Privacy & Security → Developer Mode**, turn it on and restart. The switch appears once the phone has been connected to Xcode.
6. At the top of the Xcode window pick your iPhone as the destination and press **⌘R**.
7. If iOS says the developer is untrusted: **Settings → General → VPN & Device Management**, tap your Apple account, then **Trust**. Press ⌘R again.

For the fastest build day to day, use **Product → Scheme → Edit Scheme → Run → Build Configuration → Release**.

## Add your music

- **Files or iCloud Drive:** Library → **+** → *Choose Files or Folders*. Open a folder and tap **Open** to take all of it, or tick single files.
- **AirDrop:** send an audio file to the iPhone and choose OpenEncore.
- **From a Mac in bulk:** connect the iPhone, select it in Finder, open **Files**, and drag music onto **OpenEncore**. Then in the app: Library → **+** → *Everything in the OpenEncore Folder*.

MP3, AAC, M4A/ALAC, FLAC, WAV, AIFF and CAF are supported, plus M3U, M3U8 and PLS playlists imported together with their tracks. Importing copies files, so files left in the OpenEncore folder can be deleted afterwards. Exact duplicates are skipped; **Settings → Find Duplicates** lists near matches. DRM-protected files can't be imported.

## Make it yours

Everything is in **Settings → Appearance** (the gear on Home). Changes apply at once, with a preview at the top.

- **Themes:** fourteen, starting with a black one. Change anything, then *Save This Look* to keep it alongside them.
- **Color:** light, dark or automatic; any accent color, or one taken from the cover that's playing; any background color.
- **Background:** glow, gradient, aurora, spotlight, horizon, solid, or your own photo with blur and fade.
- **Fonts:** six typefaces for headings and for everything else, and four heading weights.
- **Covers and lists:** corner rounding, covers per row, sizes, spacing, card fill, whether lists show covers and lengths, and what is drawn for music without a cover.
- **Player:** cover, circle, spinning record, cassette or edge-to-edge art; four backgrounds; five progress styles; five play buttons; centered titles; and how the mini player shows progress.
- **Home and tabs:** your own greeting, which of nine sections show and in what order, how mixes and recent songs are laid out, up to two extra tabs, and which tab opens first.
- **App icon:** thirteen.

Colors you pick are adjusted just enough to keep text readable.

To add a built-in theme, add a line to `Theme.all` in `App/OpenEncore/Model/Look.swift`. App icons are drawn by `scripts/make-icon.swift`; a new one also needs a case in `AppIcon`, in the same file as the themes.

## How it sounds

**Settings → Sound and Playback**, or the sliders button in the player.

- **Fades between songs:** smooth, gentle, through silence, drop in, filter sweep or echo out, from 1 to 12 seconds. Albums can stay gapless, and silence between songs can be skipped.
- **Soft pause and skip:** fades the music out and in instead of cutting it.
- **Equalizer:** ten bands and a set of presets.
- **Speed:** 0.5× to 2×, with the pitch kept or following the speed like a record.
- **Room:** studio, club, hall or cathedral, by any amount.
- **When the queue ends:** stop, or keep playing from your library.
- **Sleep timer:** fades out over 8 seconds, 30 seconds or a minute.

In the player, swipe the artwork to change songs and double-tap it to like one.

## Change the Rust core

Needed only if you edit something under `rust/`. Install Rust from <https://rustup.rs>, then:

```bash
./scripts/build-core.sh
```

It compiles for iPhone and Simulator, regenerates the Swift bindings and replaces the XCFramework.

## Run the tests

```bash
(cd rust && cargo test -p openencore-core)
```

```bash
(cd Packages/OpenEncoreAudio && swift test --parallel)
```

App tests: press **⌘U** in Xcode with an iPhone Simulator selected.

What only a real iPhone can prove is in [TESTING.md](TESTING.md).

## Contributing

Bug reports and pull requests are welcome. Run the tests above first, and if you changed anything under `rust/`, include the rebuilt core. For a bug, say which iPhone and iOS version you have and what you did just before it happened.

## License

[MIT](LICENSE). The packages compiled into the Rust core have their own licenses, listed in [THIRD-PARTY-LICENSES.txt](THIRD-PARTY-LICENSES.txt).
