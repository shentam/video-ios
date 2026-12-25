# Display Video Demo (iOS)

Self-test port of the Android video demo: pick a video from Photos or
paste a direct mp4 URL -> shrink to glasses limits (<=400px/side,
<=70k pixels, ~250kbps) -> upload to the Cloudflare R2 relay
(24h fingerprint reuse) -> play on Meta Ray-Ban Display via DAT.

Not included (Android-only for now): Xiaohongshu/Bilibili/TikTok/
Synology/Plex resolvers, LAN serving, audio-only mode.

## Build (on your Mac)

1. Install XcodeGen: `brew install xcodegen`
2. In this folder: `xcodegen generate`
3. Open `DisplayVideoDemo.xcodeproj`
4. Signing & Capabilities: pick your personal team.
   (Hotspot Configuration + Access Wi-Fi Information entitlements are
   already in the project via the .entitlements file.)
5. Run on your iPhone (iOS 17.2+). Meta AI app installed, Developer
   Mode on, glasses paired.
6. In app: Register -> pick/paste video -> Play.

Notes:
- Developer Mode: MetaAppID/ClientToken are "0" in Info.plist.
- Keep relay videos short (glasses cannot fetch large files;
  ~20MB / ~10min max, same as Android).
- Free Apple ID signing expires after 7 days; re-run from Xcode.
