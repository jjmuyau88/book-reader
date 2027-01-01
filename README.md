# Book Reader (macOS & iPadOS)

A native multiplatform SwiftUI PDF book reader for **Mac** and **iPad** built with `PDFKit`, `AVSpeechSynthesizer`, and `NaturalLanguage`.

## Features

- **Upload & Manage PDFs**: Import via the **Upload PDF** button (`⌘O`), drag-and-drop onto the window, or **Open With / Share** from Finder & iPad Files. Imported books are stored locally for offline reading with generated cover thumbnails.
- **Zoom In & Out**: Zoom from **25% to 500%** using toolbar `-` / `+` buttons, the zoom popover (slider + `Fit`, `75%`, `100%`, `125%`, `150%`, `200%`, `300%` presets), trackpad/touchscreen pinch-to-zoom, or `⌘=` / `⌘-` / `⌘0`.
- **Automatic Table of Contents & Section Extraction**: Uses the PDF's embedded outline when present, and automatically extracts sections from printed Table of Contents pages (with front-matter page offset calibration) or typography/heading analysis when no embedded outline exists.
- **Read Aloud with Adjustable Speed & Flexible Start Point**:
  - Built-in speech controls (Play / Pause, Previous / Next sentence, Stop) with automatic page turns and natural paragraph pauses across the entire book.
  - **Choose where to start reading from**: click **Start From** to pick any sentence on the page, click/tap directly on any line of the PDF (or **Option-Click** / right-click **Read Aloud from Here** on Mac), highlight text and click **Read Selection**, or tap the Play button next to any Bookmark or Table of Contents section.
  - Smooth speed adjustment from **0.5x to 2.5x** via quick presets (`0.75x`, `1.0x`, `1.25x`, `1.5x`, `1.75x`, `2.0x`, `2.5x`), fine slider, `+/-` buttons, or `⌘[` / `⌘]`. Speed changes apply immediately while listening.
  - Background audio playback support on iPadOS.
- **Natural Voice Selector**: Automatically prioritizes Apple's **Siri Natural / Neural / Premium / Enhanced** voices, hides robotic novelty voices by default, supports one-click voice preview, and links directly to System Settings to download additional free Apple neural voices.
- **Live Text Highlighting**: Highlights the spoken sentence and active word directly on the PDF page (auto-scrolling to keep it in view) plus a live caption strip above the player controls.
- **Reading Position & Bookmarks**: Automatically remembers your last page and sentence per book, displays library reading progress, and lets you add/jump/read/remove page bookmarks (`⌘D`).
- **Reading Themes**: Switch between **Light**, **Sepia**, and **Dark** themes (including an optional **Dark PDF Pages** mode that inverts white pages while preserving color hues).

## Running on Mac (No Xcode Required)

Run directly with Swift Package Manager:

```bash
swift run BookReader
```

Or build a standalone macOS `.app` bundle (`build/BookReader.app`):

```bash
chmod +x scripts/build_macos_app.sh
./scripts/build_macos_app.sh
open build/BookReader.app
```

## Standalone Offline App for iPhone & iPad (Free, No Xcode, Never Expires)

The bundled Progressive Web App in `web/` works on **both iPhone and iPad** with zero external dependencies (PDF.js is vendored locally), an offline Service Worker (`web/sw.js`), local IndexedDB storage for your PDFs and reading progress, pinch-to-zoom, automatic Table of Contents / section extraction, Light/Sepia/Dark themes, bookmarks, read-aloud (`0.5x`–`2.5x`) with Screen Wake Lock, and a natural/Siri voice picker.

### Option A: Permanent 100% Offline Home-Screen App (Recommended)

Because iOS/iPadOS Safari requires **HTTPS** to activate offline Service Worker caching, host the `web/` folder once on any free static HTTPS host:

1. Double-click **`Build Standalone Web App.command`** in Finder (or run `./scripts/build_pwa.sh`) to generate `build/BookReader-PWA/` and `build/BookReader-PWA.zip`.
2. Publish once for a free permanent HTTPS link:
   - **Netlify Drop:** Open [app.netlify.com/drop](https://app.netlify.com/drop) and drag the `build/BookReader-PWA` folder onto the page.
   - **Cloudflare Pages:** Upload `build/BookReader-PWA.zip` via Direct Upload.
   - **GitHub Pages:** Push this repo to GitHub and enable **Settings → Pages → GitHub Actions** (the workflow `.github/workflows/deploy-pwa.yml` is already included).
3. Open your HTTPS link once in **Safari** on your **iPhone** and/or **iPad**, then tap **Share** (bottom bar on iPhone, top bar on iPad) → **Add to Home Screen** → **Add**.
4. Launch **Book Reader** from your Home Screen — it opens fullscreen, works **100% offline** (even in Airplane Mode) with no Mac needed, and **never expires**.

### Option B: Instant Local Wi-Fi Preview (Same Network)

Double-click **`Start iPhone & iPad Server.command`** (or `Start iPad Server.command`), or run:

```bash
python3 scripts/serve_ipad.py
```

Open the printed URL (e.g. `http://<your-mac-ip>:8765`) in **Safari** on your iPhone or iPad connected to the same Wi-Fi. Your uploaded PDFs, bookmarks, and reading progress stay saved locally on your device.

## Installing Native App on iPad (Requires Xcode)

An automated iPad installer is included in this project ([scripts/install_ipad.sh](./scripts/install_ipad.sh) and double-clickable `Install on iPad.command`).

### One-Time Prerequisites on Your Mac
Building and signing a native iPadOS `.ipa` requires Apple's **iOS / iPadOS SDK**, which ships with **Xcode** (free from the Mac App Store — no paid Apple Developer account needed):

1. Install **Xcode** from the Mac App Store and open it once to install the iOS / iPadOS platform SDK.
2. Activate Xcode if `xcode-select` still points to Command Line Tools:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
3. In **Xcode → Settings → Accounts**, sign in with your Apple ID.
4. Connect your iPad via USB, tap **Trust**, and enable **Settings → Privacy & Security → Developer Mode** on your iPad.

### One-Click / One-Command Install to iPad

Double-click **`Install on iPad.command`** in Finder, or run:

```bash
./scripts/install_ipad.sh
```

The installer automatically detects your connected iPad and Apple signing team, builds the signed iPadOS app, creates `build/iPad/BookReader.ipa`, installs it onto your iPad, and launches it.

Useful options:
- **Build `.ipa` only** (for Xcode Devices, Apple Configurator, AltStore, or Sideloadly):
  ```bash
  ./scripts/install_ipad.sh --ipa-only
  ```
- **Run on iPad Simulator** (no signing required):
  ```bash
  ./scripts/install_ipad.sh --simulator
  ```
- **Specify Team ID & custom Bundle ID**:
  ```bash
  ./scripts/install_ipad.sh --team YOUR_TEAM_ID --bundle-id com.yourname.bookreader
  ```

### Running in Xcode Manually

1. Open `BookReader.xcodeproj` in Xcode (Xcode 15+ with macOS 14+ / iPadOS 17+ SDKs).
2. Select the **BookReader** target, choose your **Team** under **Signing & Capabilities**, and update the Bundle Identifier if needed.
3. Choose **My Mac**, an **iPad Simulator**, or a connected **iPad** as the destination, then press **Run (`⌘R`)**.

## Running Tests

```bash
swift test
```

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `⌘O` | Upload PDF files |
| `⌘L` | Play / Pause reading aloud |
| `⌘.` | Stop reading aloud |
| `⌘[` / `⌘]` | Decrease / Increase reading speed |
| `⌘\` | Reset reading speed to 1.0x |
| `⌘=` / `⌘-` | Zoom In / Zoom Out |
| `⌘0` | Zoom to Fit |
| `⌘D` | Toggle bookmark on current page |
