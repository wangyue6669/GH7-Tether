# GH7 Tether

Cross-platform USB tethered cinema monitor, camera controller, and wireless director-monitoring suite for the **Panasonic LUMIX DC-GH7** (macOS, iOS / iPadOS, and Android).

面向 **松下 LUMIX DC-GH7** 的跨平台 USB 联机电影监看、控机与局域网无线导演监看套件（支持 macOS、iOS / iPadOS、Android）。

---

## Features / 核心功能

- **USB Tethered Live View & Control (`PC(Tether)` & `LUMIX Flow`)**
  - Direct USB PTP live view, recording start/stop, exposure parameters (Shutter, Aperture, ISO, WB, EV), manual focus rocker, camera menu control, and framing guides.
  - Native **LUMIX Flow** in-camera `.MOV` playback with synchronized 720p HD JPEG frames + 48 kHz 24-bit PCM audio.
- **Cinema Monitoring Tools (Metal GPU Shaders)**
  - Real-time GPU Focus Peaking, Waveform / RGB Parade scopes, Live Histogram, Optical Loupe, Anamorphic / Aspect Framing Guides, and single-pass Metal optical gate transitions.
- **Wireless Director Monitoring (LAN / Bonjour)**
  - One-tap wireless broadcast from the USB-tethered host (macOS or iOS/iPadOS) to secondary iOS / iPadOS / macOS / Android monitors over local Wi-Fi.
- **Offline Verification & Zero-Telemetry Design**
  - Fully offline-first architecture with zero external network calls on startup and comprehensive unit test suites across all platforms.

---

## Repository Structure / 目录结构

```text
GH7-Tether/
├── Apps/
│   ├── GH7TetherMacControl/   # macOS 14+ Cinema Monitor & USB/Wireless Controller (SwiftUI + Metal)
│   ├── GH7TetherMobile/       # iOS / iPadOS 17+ Cinema Monitor & USB/Wireless Controller (SwiftUI + Metal)
│   ├── GH7TetherAndroid/      # Android (API 29+) Wireless / USB Director Monitor (Kotlin + Jetpack Compose)
│   └── GH7TetherMacLabA2R/    # Shared macOS USB transport & offline verification Swift package (GH7MacLabKit)
└── Docs/                      # Minimal offline fixtures referenced by macOS Xcode project resources
```

---

## Build & Test / 构建与测试

### 1. macOS (`Apps/GH7TetherMacControl`)
- **Requirements**: macOS 14+, Xcode 15+ (Swift 5.9+)
- **Run offline unit tests**:
  ```bash
  cd Apps/GH7TetherMacControl
  swift test
  ```
- **Build Xcode app**:
  Open `Apps/GH7TetherMacControl/GH7TetherMacControl.xcodeproj` in Xcode (or regenerate via `xcodegen generate` from `project.yml`), select your signing team if deploying outside ad-hoc signing, and build the `GH7TetherMacControl` scheme.

### 2. iOS / iPadOS (`Apps/GH7TetherMobile`)
- **Requirements**: iOS / iPadOS 17+, Xcode 15+ (Swift 5.9+)
- **Run offline unit tests**:
  ```bash
  cd Apps/GH7TetherMobile
  swift test
  ```
- **Build for device**:
  Open `Apps/GH7TetherMobile/GH7TetherMobile.xcodeproj` in Xcode, set your own **Signing & Capabilities → Team**, and build onto your iPhone or iPad.

### 3. Android (`Apps/GH7TetherAndroid`)
- **Requirements**: JDK 17, Android SDK (API 36), Gradle Wrapper included
- **Run unit tests / build debug APK**:
  ```bash
  cd Apps/GH7TetherAndroid
  ./gradlew testDebugUnitTest
  ./gradlew assembleDebug
  ```

---

## Camera Setup / 相机连接设置

On your **Panasonic DC-GH7**, go to `Menu → Setup (Wrench) → IN/OUT → USB → USB Mode`:
- **`LUMIX Flow`** (recommended for recording + synchronized in-camera audio/video playback), or
- **`PC(Tether)`** (classic tethered live view & parameter control).

---

## License

[MIT](./LICENSE)
