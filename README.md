<div align="center">

<img src="beamipa-banner.png" width="760" alt="BeamIPA — Wireless IPA Sideloading for Apple TV, iPhone & iPad" />

<br />

# BeamIPA

**Wireless & USB IPA sideloading, automatic provisioning, and 7-day refresh management for Apple TV, iPhone, and iPad.**

<p>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-MIT-38bdf8?style=for-the-badge&labelColor=0b1220" alt="MIT License" />
  </a>
  <a href="https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest">
    <img src="https://img.shields.io/github/v/release/nonenoobgamer-lab/BeamIPA?style=for-the-badge&color=38bdf8&labelColor=0b1220" alt="Latest Release" />
  </a>
  <a href="https://github.com/nonenoobgamer-lab/BeamIPA/releases">
    <img src="https://img.shields.io/github/downloads/nonenoobgamer-lab/BeamIPA/total?style=for-the-badge&color=34d399&labelColor=0b1220" alt="GitHub Downloads" />
  </a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Universal-818cf8?style=for-the-badge&logo=apple&logoColor=white&labelColor=0b1220" alt="macOS 15+ Universal" />
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0ea5e9?style=for-the-badge&logo=windows&logoColor=white&labelColor=0b1220" alt="Windows 10/11 x64" />
</p>

**[Website](https://beamipa.app)** · **[Download Latest](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)** · **[Setup Guides](https://beamipa.app/help)** · **[Security & Notices](https://beamipa.app/security#open-core)** · **[Troubleshooting](https://beamipa.app/troubleshooting)** · **[Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions)**

</div>

---

## Open-Core Architecture

BeamIPA follows an **open-core model**:

| Layer | License / Visibility | Contents |
| :--- | :--- | :--- |
| **`Packages/airsign-adi`** | **MIT** (Public Open Core) | Clean-room Rust `ADIProxy` trait, in-process ARM64/x86_64 ELF64 loader, and POSIX/Bionic ABI bridge for macOS & Windows (replaces vendored `omnisette` / `android-loader`). |
| **`Packages/AirSignCore`** | **MIT** (Public Open Core) | Core Swift signing pipeline, IPA extension stripper (`PlugIns`/`Watch`), Bundle ID rewriter, GrandSlam SRP-6a authentication, Apple TV/iOS pairing, GitHub `.ipa` fetcher, and `airsign-cli`. |
| **`Scripts/build-deps.sh`** | **MIT** (Public Open Core) | Reproducible dependency build script for native libraries (`OpenSSL 3.4.0`, `zsign`, `idevice-ffi`). |
| **Desktop UI, Pro & Anisette v4** | **Proprietary** (Prebuilt Releases) | macOS SwiftUI & Windows Tauri desktop UIs, `AnisetteV4` runtime, Pro tools (`GitHubIPABuilder`, `ProIPACustomizer`, 70+ app IPA Store, App Stacks, Web Queue), and `beamipa.app`. |

Third-party permissive components (`zsign` MIT, `idevice` MIT, `OpenSSL 3.4.0` Apache-2.0) are credited in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## Overview

**BeamIPA** is a desktop sideloading utility for **macOS** and **Windows** built to make **Apple TV (tvOS)**, **iPhone (iOS)**, and **iPad (iPadOS)** sideloading fast, predictable, and easy to maintain over a free 7-day Personal Team window.

| Capability | Details |
| :--- | :--- |
| **Apple TV First-Class Support** | Wireless LAN / CoreDevice discovery + **Pair by IP** with on-screen 4-digit Apple TV PIN pairing out of the box. |
| **Clean-Room Local Anisette v4 & Xcode** | Built-in loopback Anisette v4 (`127.0.0.1:6969`, backed by clean-room `airsign-adi`) on macOS & Windows—zero Xcode required—plus optional Xcode Automatic Provisioning on macOS. |
| **Web-to-Desktop Install Queue** | Queue GitHub `.ipa` repos, direct `.ipa` URLs, or AltStore feeds from your phone on **[beamipa.app](https://beamipa.app/install)** — pulled automatically by your desktop app. |
| **GitHub Repo Linking & Updates** | Paste any GitHub repo or `.git` URL to fetch `.ipa` releases, detect outdated installs, and beam updates in place. |
| **Personal Team Guardrails** | Tracks Apple's 3-app active device cap and 10 App IDs / 7-day limit, strips `PlugIns` & `Watch` extensions, and sends tiered expiration reminders (`48h`, `36h`, `12h`, `0h`). |
| **Pre-Flight Inspector & Log Doctor** | Inspect entitlements, Bundle IDs, extensions, and App ID costs before signing, plus banned profile detection and plain-English troubleshooting. |

---

## Platform Support

| Platform | Architecture / OS | Requirements | Signing Engine |
| :--- | :--- | :--- | :--- |
| **macOS** | Universal (`arm64` Apple Silicon + `x86_64` Intel) on **macOS 15 Sequoia+** | Optional: Xcode (only for Xcode Automatic Provisioning mode) | Built-in Anisette v4 (`airsign-adi`) + Xcode `xcodebuild` + `zsign` |
| **Windows** | **Windows 10 / 11 (x64)** | **Apple Devices** (or iTunes) + **Bonjour** for USB / Apple TV discovery | Built-in Anisette v4 (`airsign-adi`) + `zsign.exe` |
| **Targets** | **tvOS 14+**, **iOS 14+**, **iPadOS 14+** | Same local Wi-Fi subnet (enable **Developer Mode** on iOS/iPadOS 16+) | 3 active apps / 10 App IDs per 7d on free Apple ID |

---

## Installation

### macOS

**Homebrew (Recommended):**
```bash
brew install --cask nonenoobgamer-lab/beamipa/beamipa
```

**Manual Installer (`.dmg`):**
1. Download **`BeamIPA-1.28.dmg`** from **[beamipa.app](https://beamipa.app)** or the **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Open the `.dmg` and drag **BeamIPA.app** into **Applications**.
3. If macOS Gatekeeper warns on first launch, right-click **BeamIPA.app → Open**, or allow it in **System Settings → Privacy & Security**.

### Windows (`x64`)

1. Download **`BeamIPA-Windows-1.28.0-x64-setup.exe`** (installer) or **`BeamIPA-Windows-1.28.0-x64-portable.zip`** (portable) from **[beamipa.app](https://beamipa.app)** or the **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Run **BeamIPA Setup** (or extract the portable zip and open `BeamIPA.exe`).
3. Install **Apple Devices** (Microsoft Store) or iTunes + **Bonjour**, then run the built-in **Readiness** check inside BeamIPA.

---

## Quick Start

### 1. Pair Your Device
- **Apple TV (Wi-Fi):** Open **Settings → Remotes and Devices → Remote App and Devices**, click **Scan** (or **Pair by IP**) in BeamIPA, and enter the 4-digit TV PIN.
- **iPhone / iPad:** Enable **Settings → Privacy & Security → Developer Mode** (iOS/iPadOS 16+), connect via USB once, tap **Trust**, then use USB or Wi-Fi wirelessly.

### 2. Choose a Signing Method
- **Option A — Apple ID + Anisette (Mac & Windows):** Sign in with your Apple ID (2FA supported) using built-in Anisette v4 (`127.0.0.1:6969`), or switch/test fallback servers in **Settings → Anisette**.
- **Option B — Xcode Automatic Provisioning (macOS):** Sign into **Xcode → Settings → Accounts**, connect your device once to register its UDID, then choose **Xcode** + your Keychain certificate in **Settings → Provisioning**.

### 3. Sideload & Refresh
- **Local `.ipa`:** Drag and drop any `.ipa` onto BeamIPA (or click **Import .ipa**) and click **Sign & Install**.
- **From GitHub:** Click **From GitHub**, paste any repo URL (`owner/repo`), and click **Fetch, Sign & Install**. Link the repo to receive **Out of date** badges and one-click **Update IPA**.
- **7-Day Refreshes & Linked Apps:** Click **Refresh** before a 7-day certificate expires to re-sign in place without losing app data, or click **Link .ipa** on apps previously sideloaded elsewhere.

---

## Building the Open Core

### Rust Clean-Room ADI (`Packages/airsign-adi`)
```bash
cargo test --manifest-path Packages/airsign-adi/Cargo.toml
```

### Swift Core & CLI (`Packages/AirSignCore`)
```bash
./Scripts/build-deps.sh
swift test --package-path Packages/AirSignCore
```

---

## What's New

### v1.28 (`macOS 1.28` & `Windows 1.28.0`)
- **Clean-Room Anisette v4 Runtime (`airsign-adi`):** Replaces vendored third-party ADI loader/proxy dependencies on both macOS and Windows with our clean-room Rust ELF64 loader, POSIX/Bionic ABI bridge, and `ADIProxy`.
- **Banned Provisioning Profile Detection & Recovery:** Detects Apple Personal Team provisioning profile bans and directs users to clean burner Apple ID or manual `.p12` / `.mobileprovision` signing.
- **Open-Core Release & Acknowledgments:** Publishes `Packages/airsign-adi`, `Packages/AirSignCore`, and `Scripts/build-deps.sh` under MIT, keeps Pro features proprietary, and adds an in-app **Open-Source Acknowledgments** viewer in Settings on macOS and Windows.

<details>
<summary><strong>Full Release Archive</strong></summary>

See the complete cross-platform changelog at **[beamipa.app/changelog](https://beamipa.app/changelog)** and all release binaries/checksums under **[Releases](https://github.com/nonenoobgamer-lab/BeamIPA/releases)**.

</details>

---

## Troubleshooting & Resources

| Issue / Topic | Quick Fix | Full Guide |
| :--- | :--- | :--- |
| **Apple TV Not Showing Up** | Ensure Mac/PC & Apple TV are on the same subnet (no guest isolation), or use **Pair by IP**. | [Apple TV Pairing](https://beamipa.app/help) |
| **Provisioning Profile Banned** | Spin up a clean secondary Apple ID or switch to a `.p12` + `.mobileprovision` cert in Settings. | [Banned Profile Guide](https://beamipa.app/guides/provisioning-profile-banned) |
| **3-App Personal Team Limit** | Remove an unused sideloaded app on the device or refresh in place instead of installing a 4th. | [Personal Team Limits](https://beamipa.app/guides/apple-3-app-limit-and-10-app-ids-explained) |
| **Inspect `.ipa` Encryption** | Check FairPlay `cryptid`, Bundle ID, and extension quota cost 100% locally in your browser. | [IPA Checker](https://beamipa.app/check-ipa) |

---

## Support & Community

- **Bug Reports & Feature Requests:** [GitHub Issues](https://github.com/nonenoobgamer-lab/BeamIPA/issues) *(please include OS version, target device/OS, signing method, and exact error text)*
- **Questions & Community Help:** [GitHub Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions) or [beamipa.app/support](https://beamipa.app/support)
- **License:** Open-core components in this repository are licensed under the **[MIT License](LICENSE)**; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for upstream attributions.

<div align="center">

If BeamIPA saves you time sideloading, consider supporting ongoing development:

<a href="https://buymeacoffee.com/nonenoobgamerlab">
  <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support%20BeamIPA-ffdd00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=000000" alt="Buy Me a Coffee" />
</a>

</div>
