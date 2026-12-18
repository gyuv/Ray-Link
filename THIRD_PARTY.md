# Third-Party Notices & Lineage

**Ray-Link** is a macOS (Intel `x86_64` + Apple Silicon `arm64`) re-engineering of [**ZenLink**](https://github.com/zenvyzenshiro/zenlink) by **Zenvy Zenshiro** (GPL-3.0-only).

## Open-Source Components & References

1. **ZenLink** (`zenvyzenshiro/zenlink`, GPL-3.0)
   - Protocol architecture, AirPlay 1 FairPlay/pair-verify flow & test vectors, ADB host protocol client & scrcpy v5.0.1 control-message layout, and Liquid Glass UX design.
2. **scrcpy server (`scrcpy-server-v5.0.1`)** — Genymobile & Romain Vimont (Apache-2.0)
   - Bundled unmodified at `Resources/scrcpy-server-v5.0.1` (`SHA-256: 764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536`).
   - License: `Resources/scrcpy-LICENSE`.
3. **playfair** — UxPlay / RPiPlay / shairplay (GPL-3.0)
   - Bundled in `Sources/ThirdParty/playfair/` for AirPlay FairPlay session-key decryption.
4. **TweetNaCl** — Daniel J. Bernstein, Tanja Lange, Peter Schwabe (Public Domain)
   - Bundled in `Sources/ThirdParty/tweetnacl/` for Ed25519 & Curve25519 (X25519) cryptographic operations.
5. **Android SDK Platform-Tools (`adb`)** — Google / Android Open Source Project (Apache-2.0)
   - Not bundled; Ray-Link auto-detects an existing `adb` or downloads Google's official universal macOS `platform-tools-latest-darwin.zip` on user request.
6. **Apple Native macOS Frameworks**
   - `CoreMediaIO`, `AVFoundation`, `VideoToolbox`, `AudioToolbox`, `Vision`, `Security`, `CommonCrypto`, `CoreImage`, `dns_sd`.
