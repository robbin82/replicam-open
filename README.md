# Replicam

**3D scans with your iPhone and your own Mac.** By [nexus-void](https://nexus-void.com) · [Deutsche Fassung](README.de.md)

Capture objects and rooms with an iPhone (LiDAR), let your Mac compute the model, and view it on the
iPhone, including in AR. No subscription, no account, no cloud.

```
iPhone (Replicam app)                          Mac (Replicam Station)
 ├─ Test shot: light, focus, texture     ─┐
 ├─ Object: walk around or turntable      │  TLS (key from QR code)
 ├─ Room: ARKit + LiDAR                   ├──────────────────────► discard blurry images
 │                                        │                        photogrammetry (up to 16K, PBR)
 └─ Library, 3D/AR view, export      ◄────┘◄────────────────────── USDZ · OBJ · STL · PLY
```

App and station are available in English and German.

## Requirements

- iPhone with LiDAR and iOS 18 or later. Developed on an iPhone 15 Pro; other devices are untested.
- Mac with Apple silicon and macOS 15 or later. Developed on macOS 26; other setups are untested.
- Xcode (built with 27.3) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- An Apple ID. With a free account the app runs for **7 days** and must then be installed again from
  Xcode; with a paid Apple Developer membership it runs for a year.

There is no ready-made download: you build the app and the station yourself.

## Setup

1. **Station on the Mac**
   ```sh
   scripts/build-station.sh           # build and sign
   .build/release/replicam install    # start at login
   .build/release/replicam pair       # show the QR code
   ```
   If the macOS firewall is on, allow the station once, because macOS blocks background services
   without asking:
   ```sh
   sudo /usr/libexec/ApplicationFirewall/socketfilterfw --add "$PWD/.build/release/replicam" \
     --unblockapp "$PWD/.build/release/replicam"
   ```
2. **App on the iPhone**
   ```sh
   cp App/Local.example.xcconfig App/Local.xcconfig   # enter your team ID and bundle ID
   cd App && xcodegen && open Replicam.xcodeproj
   ```
   Connect the iPhone and press ▶ in Xcode. Allow “Local Network” on first launch.
3. **Pair:** in the app, Settings → **Pair Mac** → scan the QR code.

With [Tailscale](https://tailscale.com) active on both devices, pairing also stores an address for use
away from home. `replicam pair --host <name>` sets a different one.

## Make it yours

`replicam config` writes and shows the station's `config.json`:

| Field | Meaning | Default |
|---|---|---|
| `visionModel` | Ollama model for “Find part”; empty = off. Also selectable in the app | `qwen4:35b-a3b-nvfp4` |
| `ollamaURL` | Address of Ollama | `http://127.0.0.1:11434` |
| `slicerBundleID` | App that opens the print STL | `com.bambulab.bambu-studio` |
| `port` | Fixed port; pair again after changing it | `50800` |

- **Language:** follows the system. `REPLICAM_LANGUAGE=de` or `en` forces it for the station. Messages
  created on the Mac arrive in the Mac's language. To add a language, copy
  `Sources/ReplicamCore/Resources/en.lproj` and `App/Replicam/en.lproj`, translate them and add the code
  to `L10n.supported` and `CFBundleLocalizations`. `scripts/check-translations.py` reports missing texts.
- **Look:** colors and fonts are in `App/Replicam/Views/Theme.swift`.
- **Names:** identifiers are in `Sources/ReplicamCore/ProductInfo.swift`, `scripts/build-station.sh`
  and `App/Local.xcconfig`.

## Find part (optional)

Take a photo of a part or its part number and search MakerWorld, Printables, Thingiverse or the web for
printable models. Text is read on the iPhone. Recognizing objects needs [Ollama](https://ollama.com) on
the Mac with a model that understands images. The default model takes about 36 GB; any other vision
model from Ollama can be selected in the app under Settings → Photo recognition.

## Privacy

- Images and models only travel between your iPhone and your Mac, encrypted with a key from the QR code.
  There is no telemetry and no server of ours.
- **The QR code is the key, keep it secret.** Anyone who has it can connect to your station once they can reach it on
  the network. Do not photograph or share it, and do not show it in screenshots or videos. If someone has seen it: run
  `replicam pair --new`, then `replicam install` (restarts the station; the old key only stops working after that), and
  pair the iPhone again.
- A search opens the chosen website with your search term.
- **Photo recognition with a model that is not local:** Ollama also offers cloud models, and `ollamaURL`
  can point to another computer. Photos then leave your Mac. The app warns you when you select such a
  model and asks again **before every photo**; the station refuses to send without that consent.
  Do not send photos showing people, addresses or anything confidential.
- The iPhone deletes raw images only after the model has arrived and been verified. The Mac keeps them
  for 3 days for refinement.

## Quality levels

| Level | Object | Room |
|---|---|---|
| Maximum | 3 million polygons, 8K texture (16K from 150 images), all PBR maps | 2 million polygons, 16K, normal + AO |
| High | `full` | `medium` |
| Preview | `preview` | `preview` |

These are **upper limits**. The report for each model shows the measured values. In a test with synthetic
captures at the 8K setting, 90 images of 3 MP gave a 2K texture and about 19,000 triangles; 120 images of
12 MP gave a 4K texture and 84,000 triangles.

## Known limits

- The **turntable mode** is experimental and has not been verified with a complete real scan yet.
- The thresholds of the test shot come from synthetic images and experience, not from a large test series.
- Shiny, transparent and textureless surfaces are difficult for any photogrammetry.
- Code comments and log messages are in German.

## Development

```sh
scripts/test.sh          # tests for core, transport and station
```

| Folder | Content |
|---|---|
| `Sources/ReplicamCore` | Logic without device dependencies, protocol, translations |
| `Sources/ReplicamTransport` | Bonjour, TLS, client |
| `Sources/StationKit`, `Sources/ReplicamStation` | The Mac station |
| `App` | iOS app (SwiftUI) |

## License

[MIT](LICENSE) · © 2026 [nexus-void](https://nexus-void.com)

Bundled fonts are under the SIL Open Font License, texts in `App/Replicam/Fonts`: Space Grotesk, Tilt Neon,
Dela Gothic One, Share Tech Mono. The motion blur formula and thresholds follow SpAItial's
[capture prototype](https://github.com/spaitial-ai/spaitial-capture-prototype) (MIT-0).

Replicam is an independent project and not affiliated with Apple, Bambu Lab, Ollama, Tailscale or the
model platforms mentioned.
