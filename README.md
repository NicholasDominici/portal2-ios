# Portal 2 for iPhone, iPad, iPhone Duo, and Mac

[![CI](https://github.com/NicholasDominici/portal2-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/NicholasDominici/portal2-ios/actions/workflows/ci.yml)

Native Apple Silicon static recompilation of **Portal 2** (plus Half-Life 2, Portal, and macOS Portal Stories: Mel) with Direct3D 9 on Metal graphics, a flat Aperture Laboratories iPhone & iPhone Duo DS-mode gamepad, trackball swipe-to-look aiming, and a floating Save States dock with screenshot cards and prismatic Metal load transitions.

It is not an emulator: the Linux x86 binaries are statically lifted to C and compiled directly to native ARM64 machine code with Direct3D 9 translated to Metal (`libd3d9metal`). **No JIT or jailbreak is required.**

**You must own the game on Steam.** This repository contains only source code and build tools — no Valve binaries or game assets are included, and this project is not affiliated with Valve Corporation. Built on **[kanapitsas/source-recomp](https://github.com/kanapitsas/source-recomp)** (forked at `9b97ad0`).

## Installing

You need an **Apple Silicon Mac**, **Xcode** (with the iOS platform installed), **Rust** (from [rustup](https://rustup.rs) for the Metal renderer), and your own Steam copy of **Portal 2** (plus its Linux binaries via `download_depot 620 661`).

### 1. Prepare your Mac & fetch your Portal 2 Linux binaries

```sh
sudo xcode-select -s /Applications/Xcode.app
brew install cmake ninja xcodegen
git clone https://github.com/NicholasDominici/portal2-ios.git
cd portal2-ios
```

Open the Steam console (`open steam://open/console`) with the Steam account that owns Portal 2 and download the Linux binaries (~90 MB):

```text
download_depot 620 661
```

Wait for **“Depot download complete”**. (You also need the regular Steam **Portal 2** game folder — macOS, Windows, or `download_depot 620 621`.)

### 2. Build an unsigned slim IPA for iOS / iPadOS / iPhone Duo

```sh
./setup.sh --game portal2 --ios --ipa
```

*(Pass custom paths if Steam isn't in the default folder: `./setup.sh --game portal2 --ios --ipa "/path/to/Portal 2" "/path/to/depot_661"`.)*

This recompiles Portal 2 to native ARM64 + Metal, packages a **slim ZIP32 unsigned IPA (~100 MB)** at `dist/Portal2-iOS-unsigned.ipa` (plus `.sha256`), and exports the companion data folder `dist/Portal2-Data/` (`game/`, `prep/`, `linux/`) — **without requiring an Apple Developer certificate or connected phone during the build**.

### 3. Install on your iPhone, iPad, or iPhone Duo

#### Option A: AltStore, SideStore, Sideloadly, or LiveContainer (Recommended)

`dist/Portal2-iOS-unsigned.ipa` is a standard ZIP32 unsigned IPA (no stale `_CodeSignature` or `embedded.mobileprovision`), has iOS Files app sharing enabled (`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`), and embeds `com.apple.developer.kernel.increased-memory-limit` in the `Portal2` Mach-O executable's ad-hoc signature so re-signing tools keep it:

1. **Sideload the slim IPA** with **[Sideloadly](https://sideloadly.io/)** (USB), **[AltStore](https://altstore.io/)**, **[SideStore](https://sidestore.io/)**, or **[LiveContainer](https://github.com/LiveContainer/LiveContainer)** (no JIT or jailbreak needed).
2. **Copy the companion game data once** (~11.5 GB): drag the `game`, `prep`, and `linux` folders from `dist/Portal2-Data/` into **Finder → your iPhone/iPad → Files → Portal 2** over USB (or via the iOS **Files** app under **On My iPhone/iPad → Portal 2**). The app automatically excludes `game/`, `prep/`, and `linux/` from iCloud device backups while keeping your saves (`portal2-userdata/` and `savestates/`).
3. **Launch Portal 2.** If launched before copying data, Portal 2 displays a clear prompt naming any missing folder and lets you tap **Check Again** once copied.

> **Free Apple ID vs. Paid Apple Developer account:** Free Apple IDs work out of the box (re-sign every 7 days). Paid Apple Developer accounts sign for 1 year and preserve `com.apple.developer.kernel.increased-memory-limit` for maximum memory headroom. Keep the same Apple ID and bundle ID when updating so your saves stay intact.

#### Option B: Direct Xcode signing & USB install

If your Apple ID is signed into **Xcode → Settings → Accounts** (with an Apple Development certificate under **Manage Certificates**) and your iPhone is connected with **Settings → Privacy & Security → Developer Mode** enabled:

```sh
./setup.sh --game portal2 --ios
```

This signs, installs `build/ios/device/Portal2.app`, and copies the companion data directly over USB (`tools/ios_device.sh install` updates the app binary later without recopying data).

#### Option C: Play on macOS

```sh
./setup.sh --game portal2
```

Creates `~/Applications/Portal 2 Natif.app`. See [README.upstream.md](README.upstream.md) for Half-Life 2 (`--game hl2`), Portal (`--game portal1`), Portal Stories: Mel (`--game mel`), Puzzle Maker, and LAN co-op.

## What's included

- **Native ARM64 + Metal rendering (`libd3d9metal`)**:
  - Static x86 → C → ARM64 recompilation from [kanapitsas/source-recomp](https://github.com/kanapitsas/source-recomp) with native Direct3D 9 on Metal (`mtld3d`), 60/120 Hz frame pacing, MetalFX upscaling, optional Apple Metal Performance HUD, and OpenGL ES 3 fallback (`gl4es`).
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
  - Movable top-center **Gear** button opening a native iOS Page-Sheet Settings drawer (Save States, Quick Save/Load, Orientation `Auto/Landscape/Portrait`, FPS HUD, Metal Performance HUD, Custom Viewport, Aim Mode, Sensitivity, Gyro, CoreHaptics, and Virtual Gamepad visibility).
  - Full Bluetooth/USB controller support (DualSense, Xbox, Switch, MFi, 8BitDo) with automatic on-screen hide.

## Requirements

- **Mac (for building):** Apple Silicon Mac on macOS 15 or newer, full Xcode (iOS 17+ SDK; Xcode 27.1+ for native iPhone Duo full-screen & hinge APIs), Homebrew (`cmake`, `ninja`, `xcodegen`), Python 3.9+, and Rust (`rustup`, 1.99+ for iOS Metal).
- **iPhone / iPad / iPhone Duo:** iOS / iPadOS 17 or newer (iOS 27.1+ for iPhone Duo fold/hinge APIs) and ~12 GB free space.
- **Game files:** Your own Steam copy of Portal 2 (`portal2/`, `portal2_dlc2/`, `platform/`) and Linux depot 661 (`download_depot 620 661`).

## Building, testing, and publication audit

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
python3 tools/package_ipa.py --game portal2 --export-data dist/Portal2-Data
```

For upstream macOS/iOS architecture, Half-Life 2, Portal 1, Portal Stories: Mel, LAN co-op, and troubleshooting, see [README.upstream.md](README.upstream.md), [docs/ios.md](docs/ios.md), [docs/usage.md](docs/usage.md), and [docs/PROVENANCE.md](docs/PROVENANCE.md).

## Credits and license

Built on **[kanapitsas/source-recomp](https://github.com/kanapitsas/source-recomp)** (GNU GPL v3.0) by Raphaël Kanapitsas and contributors, along with:

- **[mtld3d](https://github.com/athei/mtld3d)** & **[kanapitsas/mtld3d](https://github.com/kanapitsas/mtld3d/tree/feat/native-host)** (zlib): Direct3D 9 on Metal renderer.
- **[gl4es](https://github.com/ptitSeb/gl4es)** (MIT): OpenGL ES translation fallback.
- **[SDL2](https://libsdl.org)** (zlib), **[FreeType](https://freetype.org)** (FTL), **[Steamworks.NET](https://github.com/rlabrecque/Steamworks.NET)** (MIT), and **[MacNativeGames](https://github.com/ly05010419/MacNativeGames)** (MIT).

Source code is licensed under **[GNU GPL v3.0](LICENSE)**. Valve Corporation owns *Portal*, *Portal 2*, *Half-Life 2*, and all game assets; no Valve code or game files are included in this repository.

Related ports: [Ocarina of Time](https://github.com/NicholasDominici/oot-ios) · [Tears of the Kingdom](https://github.com/NicholasDominici/totk-ios) · [Super Mario Odyssey](https://github.com/NicholasDominici/super-mario-odyssey-ios) · [Super Smash Bros. Ultimate](https://github.com/NicholasDominici/super-smash-bros-ultimate-ios) · [Halo: CE](https://github.com/NicholasDominici/halo-ce-ios)
