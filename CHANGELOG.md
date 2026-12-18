# Changelog

## [v1.3.3] - 2026-12-19
### Improved & Fixed
- **AirPlay 60 fps & Low-Latency Pipeline (`RLAirPlayServer` & `RLVideoRenderer`)**:
  - Switched AirPlay display advertisement from 4K (`3840x2160`) to `1920x1080` (`maxFPS: 60`) to cut Wi-Fi video bitrate & encoder load by 4×.
  - Added full AirPlay NTP timing request/response handling (`0x80 0xD2` -> `0x80 0xD3`) in `runNTPKeepaliveOnFD:` and increased mirror TCP `SO_RCVBUF` to `1 MB`.
  - Detected actual IDR keyframes (`RLAVCCContainsKeyframe`) instead of marking every AirPlay inter-frame as sync, and protected `_formatDesc` updates with `_captureLock`.
  - Disabled the 200ms RTCP keyframe storm (`key_flag=false` in `gate_only` mode) in `raylink-apple-hid` so AirPlay Wi-Fi isn't throttled to 5 fps.
- **Smooth Wi-Fi Mouse Drag & Trackpad Scrolling (`RLAppleHIDBridge` & `RLWindowController`)**:
  - Coalesced drag moves (`25ms` interval) while keeping mouse down/up instantaneous, eliminating stdin queue lag over Wi-Fi HID.
  - Replaced multi-swipe scroll storms with continuous finger-drag scrolling (`Touch Down -> Move -> 110ms Touch Up`), fixed rotated touch un-mapping, and added `⌘H` Home shortcut.

## [v1.3.2] - 2026-12-19
### Fixed
- **iPhone USB Portrait Orientation & Rotation Handling**:
  - Explicitly enforced `0°` (`Portrait`) on CoreMediaIO `AVCaptureConnection` (`videoRotationAngle` / `videoOrientation`) in `RLAppleUSBBridge`.
  - Flushed `AVSampleBufferDisplayLayer` cleanly when pixel dimensions change (`1170x2532 <-> 2532x1170`) and reset `rotationDegrees` to `0` on `resetStream` (using a dealloc-safe `RLApplyRotationToLayer` helper).
  - Updated rotated layer layout (`bounds`/`position`/`affineTransform`) to prevent aspect clipping at `90°`/`270°`, relabeled the toolbar rotate button from `⟳` to `↻90°`, and added rotation toast feedback.
- **iPhone Wi-Fi Pairing & Control (`RLAppleHIDBridge`)**:
  - Added `_remotepairing._tcp` to `NSBonjourServices` in `Info.plist` for macOS Sequoia Local Network permission compatibility.
  - Streamed `prepare-wifi` & `session` JSON lines incrementally until pipe EOF, added `hasAnyWiFiPairingRecord` status detection (`✓ iPhone Wi-Fi Paired`), and displayed clear `NSAlert` guidance/results on pairing success or error.

## [v1.3.1] - 2026-12-19
### Fixed
- Fixed launch crash (`EXC_BAD_ACCESS` stack overflow in `NSTableViewSelectionDidChangeNotification`) caused by calling `reloadData` + `selectRowIndexes:` inside `tableViewSelectionDidChange:`. Device row highlight styles now update directly via `refreshDeviceRowStyles` without re-triggering selection notifications.
- Moved AirPlay device entry construction onto the main queue inside `refreshAllDevices` to avoid cross-thread reads of `_firewallBlockingWiFi` and `_localWiFiIP`.

## [v1.3.0] - 2026-12-18
### Changed & Optimized
- **Liquid Glass Dark Redesign**: Replaced the legacy 12-button Remote Controls grid with a sleek, minimal `258pt` Liquid Glass sidebar, glowing prism badge, glassmorphic device cards, gradient primary CTA, compact 4-icon utility footer (`🔊` / `⟳` / `OBS` / `⚙`), obsidian-plum gradient canvas backdrop, and frosted welcome card.
- **Zero-Load Idle Architecture**: Slowed background device polling to `10.0s` (paused completely during active mirroring), removed idle `raylink-apple-hid probe` subprocess spawning, started CoreAudio `RLAudioEngine` lazily only when audio packets arrive, and cached `adb` device properties (`getprop`) per serial.

## [v1.2.1] - 2026-12-18
### Added & Fixed
- **Universal macOS CoreDevice Wi-Fi Control (`raylink-apple-hid`)**: Bundled `x86_64` + `arm64` `CoreDevice RemotePairing` + `UniversalHID` helper for wireless iPhone/iPad mouse & keyboard control on Intel & Apple Silicon Macs after one-time USB pairing (`iOS 17+` Developer Mode).
- **Windows 10/11 64-bit Release Pipeline**: Fixed `SHA256SUMS-Windows.txt` file locking in CI and published `Ray-Link-v1.2.1-Windows-x64-Portable.exe`, `Setup.exe`, `Setup-Direct.exe`, and `Manual.zip`.

## [v1.2.0] - 2026-12-18
- Added `RLAppleHIDBridge` Objective-C integration, `raylink-apple-hid` crate, and `⚡ Enable iPhone Wi-Fi Control (1× USB)` workflow.

## [v1.1.1] - 2026-12-18
- Auto-started AirPlay Wi-Fi Receiver on launch (`port 7100`).
- Added LAN reachability probe & 1-click **`🔓 Allow Wi-Fi in macOS Firewall`** action.
- Fixed `CoreMediaIO` USB `AVMediaTypeMuxed` screen capture discovery and filtered out wireless Continuity Camera.

## [v1.1.0] - 2026-12-18
- Added **Windows 10/11 (64-bit)** workspace (`Windows/`) with Direct3D 11, Media Foundation, WASAPI, and `Scripts/install.ps1`.

## [v1.0.0] - 2026-12-18
- Initial macOS Universal (`x86_64` + `arm64`) release of Ray-Link re-engineered from ZenLink.
