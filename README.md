<img src="docs/icon.webp" width="128" alt="The Sweep icon">

# Sweep

Clean up the photo library on your Mac. Swipe left to delete, right to keep. The biggest photos and videos come first.

![Sweep: photos and videos are swiped left into the bin, or right to keep them](docs/sweep.webp)

[Download the film with sound](docs/sweep.mp4?raw=true) (11 MB)

## How it works

1. Swipe through your photos and videos. The size is under each one.
2. Click the bin at the top right to see everything you deleted. You can still keep any of it.
3. Click Move to Recently Deleted. macOS asks you to confirm.

Your library does not change before step 3. After it, Photos keeps the items in Recently Deleted for 30 days. Sweep never deletes anything permanently. If you need the space today, choose Delete All in Recently Deleted yourself.

<p>
  <img src="docs/pull.webp" width="49%" alt="A photo is pulled to the left and orange grows out of the bin">
  <img src="docs/dark.webp" width="49%" alt="Dark appearance: a photo is pulled to the right and blue grows out of the check">
</p>
<p>
  <img src="docs/review.webp" width="49%" alt="The review shows everything in the bin with its size">
  <img src="docs/done.webp" width="49%" alt="The last screen shows how much was moved to Recently Deleted">
</p>

## Keys

| Key | |
|---|---|
| Left arrow | Delete |
| Right arrow | Keep |
| `U` or Cmd Z | Undo |
| Space | Play a video, or show the whole photo |
| `I` | Info |
| `M` | Video sound on or off |
| Cmd Return | Review |
| Cmd , | Settings |

You can also use the mouse, two fingers on a trackpad, or the buttons. The menu at the top right changes the order and shows only photos, videos or screenshots.

## Privacy

- No account, no server, no tracking. The app runs in the macOS sandbox.
- It asks for access to Photos. It uses the network only to let Photos play your own iCloud videos.
- Items that are only in iCloud work too. Their size is read without downloading them.
- Your choices are stored on your Mac, as a list of identifiers. You can stop halfway and go on later.

## Install

You need macOS 14 or newer. Sweep was tested on macOS 27 with Apple silicon. It is also built for older versions and for Intel, but not tested there.

1. Download `Sweep-0.1.0.dmg` from the [latest release](https://github.com/MurmKurk/sweep/releases/latest) and open it.
2. Drag Sweep to Applications and open it from there.
3. macOS blocks it the first time, because Apple has not notarized it. Open System Settings, click Privacy & Security, scroll down and click Open Anyway.

### Build it yourself

You need the full Xcode, the command line tools alone are not enough. Sweep was built with Xcode 27.2. Older versions were not tried. macOS does not block an app that you built yourself.

```bash
git clone https://github.com/MurmKurk/sweep.git
cd sweep
./scripts/build-app.sh --install
```

This makes a universal app of 2.1 MB for Apple silicon and Intel. With an "Apple Development" certificate in your keychain the app is signed with it, and macOS remembers the Photos permission between builds. Without one, macOS may ask again after every build.

`./scripts/make-dmg.sh` packs the app into a disk image of 1.1 MB for other people, without your certificate in it.

## Development

No dependencies: SwiftUI, Metal, PhotoKit and AVFoundation.

- `Sources/SweepCore` has the stack of cards, undo, order and filter, the calls to Photos, and the physics of the paper in `World.swift`.
- `Sources/Sweep` has the app. `Stage*.swift` draws the paper with Metal, `SoundBox.swift` makes the sounds in code.
- `swift test` runs the tests.
- `./scripts/make-film.sh` makes the film and the pictures above. The app draws them itself, without a window. The photos in them are drawn in code too.

VoiceOver can read and press everything. With Reduce Motion nothing flies.

## License

MIT, see `LICENSE`. Credits are in `THIRD_PARTY.md`.
