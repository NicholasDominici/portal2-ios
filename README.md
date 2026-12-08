# Portal 2 for iPhone, iPad, iPhone Duo, and Mac

[![CI](https://github.com/NicholasDominici/portal2-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/NicholasDominici/portal2-ios/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/NicholasDominici/portal2-ios?label=Download%20IPA)](https://github.com/NicholasDominici/portal2-ios/releases/latest)

Native Apple Silicon static recompilation of **Portal 2** (plus Half-Life 2, Portal, and macOS Portal Stories: Mel) with Direct3D 9 on Metal graphics, in-app Steam library download & Files import, a flat Aperture Laboratories iPhone & iPhone Duo DS-mode gamepad, trackball swipe-to-look aiming, and a floating Save States dock with screenshot cards and prismatic Metal load transitions.

It is not an emulator: the Linux x86 binaries are statically lifted to C and compiled directly to native ARM64 machine code with Direct3D 9 translated to Metal (`libd3d9metal`). **No JIT, jailbreak, or Mac build is required.**

## Screenshots

<table>
  <tr>
    <td align="center" width="58%">
      <img src="docs/images/setup-steam.jpg" alt="Liquid Glass Steam Setup (Landscape)" /><br />
      <sub><b>Liquid Glass Setup (Landscape)</b> — In-app Steam login & Files import</sub>
    </td>
    <td align="center" width="42%">
      <img src="docs/images/setup-portrait.jpg" alt="Liquid Glass Steam Setup (Portrait)" /><br />
      <sub><b>Portrait Setup</b> — AutoFill sign-in & live status rows</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="58%">
      <img src="docs/images/gameplay-savestates.jpg" alt="Portal 2 Aperture Touch Controls and Save States Dock" /><br />
      <sub><b>Aperture Touch Gamepad & Floating Save States</b> — 8 screenshot slots</sub>
    </td>
    <td align="center" width="42%">
      <img src="docs/images/duo-ds-mode.jpg" alt="iPhone Duo DS Mode Split-Screen" /><br />
      <sub><b>iPhone Duo DS Mode</b> — Upper gameplay screen, lower Aperture deck</sub>
    </td>
  </tr>
</table>

## Quick Install (iPhone, iPad, & iPhone Duo)

### Step 1: Download & sideload the IPA

1. Download **`Portal2-iOS-unsigned.ipa`** from **[GitHub Releases](https://github.com/NicholasDominici/portal2-ios/releases/latest)**.
2. Sideload it onto your iPhone, iPad, or iPhone Duo using **[AltStore](https://altstore.io/)**, **[SideStore](https://sidestore.io/)**, **[Sideloadly](https://sideloadly.io/)**, or **[LiveContainer](https://github.com/LiveContainer/LiveContainer)**.

> **Free Apple ID vs. Paid Apple Developer account:** Free Apple IDs work out of the box (refresh every 7 days). Paid Apple Developer accounts sign for 1 year and preserve the `increased-memory-limit` entitlement for extra RAM headroom. Keep the same Apple ID and bundle ID when updating so your saves stay intact.

### Step 2: Add Portal 2 inside the app (pick Option A or Option B)

Open **Portal 2** on your device to launch the built-in Liquid Glass setup screen (also available anytime under **Settings → Game Data & Steam Import**).

#### Option A: Sign in with Steam (Easiest — Automatic Download)

1. Enter your **Steam username** and **password** (supports 1-tap iOS **Passwords / Face ID AutoFill**) and tap **Sign in** — or tap **Scan QR code from another device** to approve with the Steam Mobile App on a second phone/tablet.
2. Approve the **Steam Guard** notification in the Steam Mobile App (or enter your 5-character Authenticator / Email code).
3. The login card collapses to **`Logged in as: <account>`** and automatically downloads **both Portal 2 and its Steam Linux build (`depot 661`)** straight from Steam with live per-item progress (and automatic SHA-1 resume), prepares the runtime modules on-device in under a second, and unlocks **Play**.

*(Nothing is stored on external servers — sign-in talks directly to Steam using RSA-encrypted credentials or Steam's QR auth.)*

#### Option B: Import from Files (Using Your Steam Linux Build)

Already have Portal 2 on a PC, Mac, Linux machine, or Steam Deck? Grab the game files + Steam Linux build once and import them straight inside the app:

1. **Get the Steam Linux build (`depot 661`)** (~90 MB):
   - **On Windows or macOS:** Open **`steam://open/console`** in your browser (or launch Steam with `-console`), then run:
     ```text
     download_depot 620 661 8940703274703023246
     ```
     Wait for **“Depot download complete”** — Steam prints the exact `depot_661` folder path (containing `portal2_linux`, `bin/linux32/`, and `portal2/bin/linux32/`). *(The manifest ID pins the exact Linux build matching the statically recompiled binary, even after future Steam updates.)*
     *(If Portal 2 isn't already installed on that machine, also run `download_depot 620 621` for the game data.)*
   - **On Linux or Steam Deck:** Your existing `steamapps/common/Portal 2/` folder already contains **both** the game files (`portal2/`, `portal2_dlc1/`, `portal2_dlc2/`, `platform/`) **and** the Linux build (`portal2_linux`, `bin/linux32/`, `portal2/bin/linux32/`) in one folder!
2. **Transfer to your iPhone/iPad:** Copy the folder(s) via iCloud Drive, AirDrop, a USB drive, or **Finder → your iPhone/iPad → Files**.
3. **Import in-app:** Switch to the **Files** tab, tap **Choose Folder from Files**, and select your folder (you can pick a combined Linux Portal 2 folder, or import your Portal 2 game folder and `depot_661` folder one after the other).
4. Portal 2 automatically copies the files, generates its runtime modules on-device in under a second, excludes game data from iCloud backups (while keeping your saves backed up), and unlocks **Play**.

## What's included

- **In-App Steam Downloader & Files Importer**:
  - Native iOS Liquid Glass setup screen (portrait & landscape) with iOS Passwords AutoFill sign-in, Steam Guard push/code approval, second-device QR sign-in, collapsed `Logged in as:` progress view, Zstd/LZMA/ZIP chunk decompression, and automatic SHA-1 resume for both Portal 2 and its Steam Linux build (`depot 661`).
  - Import any Portal 2 game folder, `depot_661` Linux build, or combined Linux/Steam Deck install from the iOS Files app (`UIDocumentPickerViewController`), with automatic on-device ELF module preparation (`p2_elfprep`) — no Mac required.
- **Native ARM64 + Metal rendering (`libd3d9metal`)**:
  - Static x86 → C → ARM64 recompilation with native Direct3D 9 on Metal (`mtld3d`), iOS-tuned memory caps, 60/120 Hz frame pacing, MetalFX upscaling, optional Apple Metal Performance HUD, and OpenGL ES 3 fallback (`gl4es`).
- **Floating Save States Dock**:
  - Frosted-glass bottom dock anchored over the live game viewport (floating cleanly at the bottom of the **upper game screen** in iPhone Duo DS Mode so the lower gamepad stays unobstructed).
  - 8 persistent slots backed by native Source Engine `.sav` files (`VEngineClient015::ClientCmd_Unrestricted`) paired with live 16:9 JPEG screenshots captured directly from Metal or OpenGL ES.
  - **Touch**: tap **`SAVE`** in the top bar (or **Gear → Save States** from menus or gameplay), tap **`+ Save`** or the dashed **`+ Save State`** card to save with an iOS screenshot swoop animation, tap any slot card to load with a Siri-palette chromatic Metal ripple transition, press-and-hold any card to **Overwrite** or **Delete**, or tap the game above to dismiss.
  - **Controllers**: press `L2 + R2 + Options` (or `L1 + R1 + Options`) on any controller to toggle the dock, D-pad / Left Stick to glide the focus ring, `A` to load/save (or hold `A` / press `Y` for the inline Overwrite/Delete pill), `X` to quick-save, and `B` to dismiss.
- **Flat Portal 2 / Aperture Laboratories Touch Gamepad & iPhone Duo DS Mode**:
  - Pure 1:1 Portal 2 controls (`BLUE`, `ORANGE`, `JUMP`, `USE`, smart hybrid tap-latch / hold `CROUCH`, `ZOOM`, `SAVE`, `PAUSE`) — zero generic console placeholders and zero unreliable back-tap triggers.
  - Enlarged dynamic left analog walk stick with linear Source move-response patching (`joy_response_move = 0`) and folded Duo cover camera-dot clearance.
  - Right-half **trackball Swipe-to-Look** aiming (1:1 relative motion, `1.0× → 2.4×` smoothstep acceleration, exponential flick inertia, instant touch-down brake, no floating look reticle), plus optional virtual look stick and 100 Hz view-aligned CoreMotion gyro aiming.
  - Half-folded & portrait **iPhone Duo DS Mode** (`UIHingeInteraction` + `divisionRegionKind`) placing gameplay on the upper display and a flat midnight-slate Aperture Laboratories deck on the lower display, plus Custom Landscape Viewport scaling/offsetting and **External TV pad-only mode** (AirPlay / USB-C).
  - Movable top-center **Gear** button opening a native iOS Page-Sheet Settings drawer (Save States, Quick Save/Load, Game Data & Steam Import, Orientation `Auto/Landscape/Portrait`, FPS HUD, Metal Performance HUD, Custom Viewport, Aim Mode, Sensitivity, Gyro, CoreHaptics, Tutorial Hints toggle, and Virtual Gamepad visibility).
  - Full Bluetooth/USB controller support (DualSense, Xbox, Switch, MFi, 8BitDo) with automatic on-screen hide.

## Building from Source (Optional — Apple Silicon Mac)

If you prefer to compile the app or macOS port yourself, you need an **Apple Silicon Mac** (macOS 15+), **Xcode** (iOS 17+ SDK; Xcode 27.1+ for iPhone Duo fold/hinge APIs), **Homebrew** (`cmake`, `ninja`, `xcodegen`), **Rust** ([rustup](https://rustup.rs)), and your Steam copy of Portal 2 + Linux `depot 661`.

```sh
sudo xcode-select -s /Applications/Xcode.app
brew install cmake ninja xcodegen
git clone https://github.com/NicholasDominici/portal2-ios.git
cd portal2-ios

# Build slim unsigned IPA (~100 MB) at dist/Portal2-iOS-unsigned.ipa
./setup.sh --game portal2 --ios --ipa

# Or sign & install directly over USB with your Xcode Apple ID
./setup.sh --game portal2 --ios

# Or build & play natively on macOS (~/Applications/Portal 2 Natif.app)
./setup.sh --game portal2
```

*(Pass custom paths if Steam isn't in the default folder: `./setup.sh --game portal2 --ios --ipa "/path/to/Portal 2" "/path/to/depot_661"`.)*

### Testing & publication audit

Run the full source test suite (no game files required):

```sh
make check
make build/abi-smoke-ubsan && ./build/abi-smoke-ubsan
python3 tools/audit_publication.py --staged --history
```

To package an unsigned IPA directly after an existing build:

```sh
python3 tools/build_ios.py --target device --release --deps deps/ios-deps/device \
  --unsigned --ipa dist/Portal2-iOS-unsigned.ipa
```

For upstream macOS/iOS architecture, Half-Life 2, Portal 1, Portal Stories: Mel, LAN co-op, and troubleshooting, see [README.upstream.md](README.upstream.md), [docs/ios.md](docs/ios.md), [docs/usage.md](docs/usage.md), and [docs/PROVENANCE.md](docs/PROVENANCE.md).

## Credits, disclaimer, and license

Built on **[kanapitsas/source-recomp](https://github.com/kanapitsas/source-recomp)** (forked at `9b97ad0`, GNU GPL v3.0) by Raphaël Kanapitsas and contributors, along with:

- **[mtld3d](https://github.com/athei/mtld3d)** & **[kanapitsas/mtld3d](https://github.com/kanapitsas/mtld3d/tree/feat/native-host)** (zlib): Direct3D 9 on Metal renderer.
- **[gl4es](https://github.com/ptitSeb/gl4es)** (MIT): OpenGL ES translation fallback.
- **[SDL2](https://libsdl.org)** (zlib), **[FreeType](https://freetype.org)** (FTL), **[Steamworks.NET](https://github.com/rlabrecque/Steamworks.NET)** (MIT), and **[MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (MIT).

**You must own the game on Steam.** This repository contains only source code and build tools — no Valve binaries or game assets are included, and this project is not affiliated with Valve Corporation. Valve Corporation owns *Portal*, *Portal 2*, *Half-Life 2*, and all game assets. Source code is licensed under **[GNU GPL v3.0](LICENSE)**.

Related ports: [Ocarina of Time](https://github.com/NicholasDominici/oot-ios) · [Tears of the Kingdom](https://github.com/NicholasDominici/totk-ios) · [Super Mario Odyssey](https://github.com/NicholasDominici/super-mario-odyssey-ios) · [Super Smash Bros. Ultimate](https://github.com/NicholasDominici/super-smash-bros-ultimate-ios) · [Halo: CE](https://github.com/NicholasDominici/halo-ce-ios)
