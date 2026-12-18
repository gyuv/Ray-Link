<p align="center">
  <img src="Resources/assets/raylink-logo-3d.svg" width="160" height="160" alt="Ray-Link 3D Logo">
</p>

<h1 align="center">⚡ Ray-Link</h1>

<h3 align="center">Your Phone, on Every Mac &amp; Windows PC — Intel Mac, Apple Silicon &amp; Windows 10/11.</h3>

<p align="center">
  <b>iPhone, iPad &amp; Android screen mirroring &amp; control for macOS &amp; Windows</b> — re-engineered from <a href="https://github.com/zenvyzenshiro/zenlink"><b>ZenLink</b></a> as an ultra-lightweight <b>Universal Mach-O binary (<code>x86_64</code> + <code>arm64</code>)</b> for Mac + native <b>Rust / Direct3D 11</b> for Windows.<br>
  Zero-driver USB &amp; AirPlay Wi-Fi for iOS/iPadOS · 60–120 fps Hardware VideoToolbox / Media Foundation · Android ADB &amp; scrcpy over USB or same Wi-Fi · OCR · OBS Ready.
</p>

<p align="center">
  <a href="https://github.com/gyuv/Ray-Link/releases/latest"><img src="https://img.shields.io/badge/⬇_Download-v1.3.0_Mac_%2B_Windows-FF4FA3?style=for-the-badge" alt="Download v1.3.0"></a>
  <a href="https://github.com/gyuv/Ray-Link"><img src="https://img.shields.io/badge/macOS-Intel_x86__64_%2B_Apple_Silicon_arm64-38DBFA?style=for-the-badge&logo=apple&logoColor=white" alt="Universal macOS"></a>
  <a href="https://github.com/gyuv/Ray-Link"><img src="https://img.shields.io/badge/Windows-10_%2F_11_64--bit-0078D4?style=for-the-badge&logo=windows&logoColor=white" alt="Windows 10/11"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-8B5CF6?style=for-the-badge" alt="License GPL-3.0"></a>
</p>

<p align="center">
  <code>iPhone</code> · <code>iPad</code> · <code>Android</code> · <code>Intel Mac</code> · <code>Apple Silicon M1–M4</code> · <code>Windows 10/11</code> · <code>USB</code> · <code>Same Wi-Fi</code> · <code>AirPlay</code> · <code>CoreMediaIO</code> · <code>scrcpy v5.0.1</code> · <code>OCR</code> · <code>OBS Clean</code>
</p>

<p align="center">
  <img src="Resources/assets/hero-3d-banner.svg" width="100%" alt="Ray-Link 3D Motion Banner">
</p>

---

## ✨ Why Ray-Link?

Ray-Link takes [**ZenLink**](https://github.com/zenvyzenshiro/zenlink)'s battle-tested protocols and re-engineers the entire stack natively on macOS using Apple's own hardware frameworks — **no Electron, no Python runtime, no Homebrew dependencies, and no Windows driver hacks**:

| Capability | Ray-Link on macOS (Intel &amp; Apple Silicon) |
| :--- | :--- |
| **🪶 Ultra-Lightweight Universal Install** | Single **Universal `.app` (`x86_64` + `arm64`)** under **~3 MB** compressed. Runs natively on Intel Macs and Apple Silicon M-series Macs on macOS 13+. |
| **🍎 iPhone / iPad · USB (Zero Driver)** | Native **CoreMediaIO + AVFoundation** screen &amp; audio capture over Lightning / USB-C. No third-party USB driver swaps or Developer Mode required for 60 fps picture + sound. |
| **📡 iPhone / iPad · Wi-Fi (AirPlay + Mouse &amp; Keyboard Control)** | Built-in **AirPlay 1 Mirroring Receiver** (auto-starts on launch) + **CoreDevice Wi-Fi HID (`RemotePairing` + `UniversalHID`)** for **full mouse touch, drag, scroll &amp; keyboard control on Intel &amp; Apple Silicon Macs** over the same Wi-Fi (after a one-time 5s USB pairing with Developer Mode ON on iOS 17+). |
| **🤖 Android · USB &amp; Same Wi-Fi** | Native **ADB Host Protocol client** + bundled **`scrcpy-server-v5.0.1`** (60–120 fps, H.264 / H.265, 48 kHz stereo PCM sound on Android 11+). Auto-detects `adb` or installs Google's official Universal `platform-tools` (~8 MB) in one click. |
| **📶 Seamless Wi-Fi Pairing (QR &amp; 1-Click)** | Switch any USB Android phone to Wi-Fi in one click (`tcpip:5555`), or scan Ray-Link's live **Wireless Debugging QR Code** (`_adb-tls-pairing._tcp`) on Android 11+. |
| **⚡ Hardware VideoToolbox + Metal Layer** | Zero-copy `AVSampleBufferDisplayLayer` hardware decoding on Intel QuickSync and Apple Silicon Media Engine. |
| **🔍 Apple Vision OCR (`⌘C` / Toolbar)** | Extracts readable text directly from the live mirrored phone frame using macOS `VNRecognizeTextRequest` and copies it to your Mac clipboard. |
| **🎬 OBS Clean Mode (`⌘B`) &amp; Snapshots (`⌘S`)** | Collapses the Liquid Glass sidebar for clean OBS Window/ScreenCaptureKit capture, plus instant full-resolution PNG snapshots to Desktop. |
| **📂 Drag &amp; Drop APK / File Push** | Drop an `.apk` onto the mirror window to install via `adb install -r`, or drop any file to push straight to `/sdcard/Download/`. |
| **🧩 Android Apps Launcher (`⌘L`)** | Browse installed Android apps and launch any app directly from your Mac. |

---

## ⚙️ Motion Architecture Pipeline

<p align="center">
  <img src="Resources/assets/architecture-motion.svg" width="100%" alt="Ray-Link Animated Architecture Pipeline">
</p>

---

## 📦 Lightweight Install (macOS &amp; Windows)

### 🍎 macOS (Intel `x86_64` + Apple Silicon `arm64`)
**Option 1: One-Line Terminal Install (Fastest)**
```bash
curl -fsSL https://raw.githubusercontent.com/gyuv/Ray-Link/main/Scripts/install.sh | bash
```
*Downloads the latest signed Universal release (~2.2 MB), verifies SHA-256, clears macOS quarantine flags, installs to `/Applications/Ray-Link.app`, and launches it.*

**Option 2: DMG / ZIP Download**
1. Download **`Ray-Link-v1.3.0-macOS-Universal.dmg`** (or `.zip`) from [**GitHub Releases**](https://github.com/gyuv/Ray-Link/releases/latest).
2. Drag **`Ray-Link.app`** into **Applications** and open it.

**Option 3: Build Universal Binary from Source**
```bash
git clone https://github.com/gyuv/Ray-Link.git
cd Ray-Link
chmod +x Scripts/build_universal.sh
./Scripts/build_universal.sh
open dist/Ray-Link.app
```

---

### 🪟 Windows 10 / 11 (64-bit)
**Option 1: One-Line PowerShell Install (Fastest)**
```powershell
irm https://raw.githubusercontent.com/gyuv/Ray-Link/main/Scripts/install.ps1 | iex
```
*Downloads the lightweight Portable/Direct Windows `.exe` (~9 MB), verifies SHA-256, adds a Start Menu shortcut, and launches Ray-Link.*

**Option 2: Portable / Setup Installer**
1. Download **`Ray-Link-v1.3.0-Windows-x64-Portable.exe`** (no installation needed) or **`Ray-Link-v1.3.0-Windows-x64-Setup.exe`** from [**GitHub Releases**](https://github.com/gyuv/Ray-Link/releases/latest).
2. Supports **Apple Driver**, **Studio USB (libusb0)**, **AirPlay Wi-Fi**, and **Android USB / Wi-Fi**, with Media Foundation + Direct3D 11 + WASAPI sound + Windows OCR.

**Option 3: Build Windows from Source**
```powershell
git clone https://github.com/gyuv/Ray-Link.git
cd Ray-Link\Windows
.\"Start ZenLink.bat"
```
*To build Windows release packages locally:* `powershell -ExecutionPolicy Bypass -File .\build_portable_release.ps1` (requires Rust + Inno Setup 6).

---

To cleanly remove Ray-Link on macOS:
```bash
bash Scripts/uninstall.sh
```
On Windows, uninstall from **Settings → Apps** or run `Windows\Uninstall-ZenLink.bat`.

---

## 🔌 Connection Modes

| Mode | Transport | Video / Audio | Control &amp; Notes |
| :--- | :--- | :--- | :--- |
| **iPhone / iPad · USB** | Lightning / USB-C (`CoreMediaIO` + `usbmuxd`) | Up to 60 fps native resolution + synced audio | Plug in cable &amp; tap **Trust This Computer**. No Developer Mode needed. |
| **iPhone / iPad · Wi-Fi** | Same Wi-Fi (`AirPlay` port `7100` + `CoreDevice RemotePairing`) | H.264 / HEVC up to 4K + AAC-ELD 44.1 kHz audio | **Picture + Sound** immediately (Control Center → Screen Mirroring → `Ray-Link`). **Full Mouse &amp; Keyboard Control** on Intel &amp; Apple Silicon Macs after a one-time USB pairing (`⚡ Enable iPhone Wi-Fi Control`, iOS 17+ Developer Mode ON). |
| **Android · USB** | USB Cable (`ADB` + `scrcpy v5.0.1`) | H.264 / H.265 up to 120 fps + 48 kHz PCM audio (Android 11+) | Full touch, drag, scroll, keyboard, clipboard, APK &amp; file drop, stealth dim, apps launcher. |
| **Android · Wi-Fi** | Same Wi-Fi (`ADB` TCP/IP or TLS) | Same as USB (up to 120 fps + audio) | 1-click switch from USB (`Wi-Fi / QR` button), QR code scan, or 6-digit Wireless Debugging pairing code. |

---

## ⌨️ Keyboard Shortcuts

| Shortcut | Action |
| :---: | :--- |
| **`⌘ + ,`** | Open Settings |
| **`⌘ + F`** | Toggle Full Screen |
| **`⌘ + B`** | Toggle OBS Clean Borderless Mode |
| **`⌘ + R`** | Rotate Mirror View 90° |
| **`⌘ + C`** | Copy On-Screen Text via Apple Vision OCR |
| **`⌘ + S`** | Save Full-Resolution PNG Snapshot to Desktop |
| **`⌘ + M`** | Mute / Unmute Device Audio |
| **`⌘ + W`** | Open Android Wi-Fi / QR Pairing Setup |
| **`⌘ + L`** | Open Android Apps Launcher |
| **`⌘ + V`** | Paste Mac Clipboard into Android Device |

---

## 🧪 Protocol Verification

Run the Universal (`x86_64` + `arm64`) protocol, cryptography, VideoToolbox, AudioToolbox, and Vision OCR test suite:
```bash
clang -fobjc-arc -arch x86_64 -arch arm64 -mmacosx-version-min=13.0 -O2 -I Sources \
  Sources/ThirdParty/playfair/*.c \
  Sources/ThirdParty/tweetnacl/tweetnacl.c \
  Sources/RayLinkModels.m Sources/RLAudioEngine.m Sources/RLVisionOCR.m \
  Sources/RLVideoRenderer.m Sources/RLAirPlayServer.m Sources/RLADBClient.m \
  Sources/RLScrcpySession.m Tests/test_protocols.m \
  -framework Cocoa -framework AppKit -framework AVFoundation -framework CoreMedia \
  -framework CoreVideo -framework VideoToolbox -framework AudioToolbox \
  -framework CoreImage -framework QuartzCore -framework CoreText -framework Vision -framework Security \
  -o /tmp/raylink_tests && /tmp/raylink_tests
```

---

## 🌟 Credits, Lineage &amp; License

- **Re-engineered for macOS (Intel &amp; Apple Silicon)** by [**@gyuv**](https://github.com/gyuv)
- **Original Project**: [**ZenLink**](https://github.com/zenvyzenshiro/zenlink) created by **Zenvy Zenshiro** (`GPL-3.0`)
- **Open-Source Components**: [**scrcpy server v5.0.1**](https://github.com/Genymobile/scrcpy) (`Apache-2.0`) · [**playfair**](https://github.com/FDH2/UxPlay) (`GPL-3.0`) · [**TweetNaCl**](https://tweetnacl.cr.yp.to/) (`Public Domain`) · **Google Android Platform-Tools `adb`** (`Apache-2.0`)
- **License**: Distributed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) and [THIRD_PARTY.md](THIRD_PARTY.md).
