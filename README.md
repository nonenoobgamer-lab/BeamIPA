<div align="center">

<img src="beamipa-banner.png" width="760" alt="BeamIPA — Wireless IPA Sideloading for Apple TV, iPhone & iPad" />

<br />

# BeamIPA

**Wireless & USB IPA sideloading, automatic provisioning, and 7-day refresh management for Apple TV, iPhone, and iPad.**

<p>
  <a href="https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest">
    <img src="https://img.shields.io/github/v/release/nonenoobgamer-lab/BeamIPA?style=for-the-badge&color=38bdf8&labelColor=0b1220" alt="Latest Release" />
  </a>
  <a href="https://github.com/nonenoobgamer-lab/BeamIPA/releases">
    <img src="https://img.shields.io/github/downloads/nonenoobgamer-lab/BeamIPA/total?style=for-the-badge&color=34d399&labelColor=0b1220" alt="GitHub Downloads" />
  </a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Universal-818cf8?style=for-the-badge&logo=apple&logoColor=white&labelColor=0b1220" alt="macOS 15+ Universal" />
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0ea5e9?style=for-the-badge&logo=windows&logoColor=white&labelColor=0b1220" alt="Windows 10/11 x64" />
</p>

**[Website](https://beamipa.app)** · **[Download Latest](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)** · **[Setup Guides](https://beamipa.app/help)** · **[Install Queue & Feeds](https://beamipa.app/feeds)** · **[Troubleshooting](https://beamipa.app/troubleshooting)** · **[Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions)**

</div>

---

> **Distribution Note:** Both the macOS and Windows applications are distributed as closed-source prebuilt binaries. Download official installers directly from **[beamipa.app](https://beamipa.app)** or the **[Releases](https://github.com/nonenoobgamer-lab/BeamIPA/releases)** page.

---

## Overview

**BeamIPA** is a desktop sideloading utility for **macOS** and **Windows** built to make **Apple TV (tvOS)**, **iPhone (iOS)**, and **iPad (iPadOS)** sideloading fast, predictable, and easy to maintain over a free 7-day Personal Team window.

| Capability | Details |
| :--- | :--- |
| **Apple TV First-Class Support** | Wireless LAN / CoreDevice discovery + **Pair by IP** with on-screen 4-digit Apple TV PIN pairing out of the box. |
| **Dual Signing Backends** | **Apple ID + Anisette** (macOS & Windows, no Xcode needed) or **Xcode Automatic Provisioning** (macOS Keychain). |
| **Web-to-Desktop Install Queue** | Queue GitHub `.ipa` repos, direct `.ipa` URLs, or AltStore feeds from your phone on **[beamipa.app](https://beamipa.app/install)** — pulled automatically by your desktop app. |
| **GitHub Repo Linking & Updates** | Paste any GitHub repo or `.git` URL to fetch `.ipa` releases, detect outdated installs, and beam updates in place. |
| **Personal Team Guardrails** | Tracks Apple's 3-app active device cap and 10 App IDs / 7-day limit, strips `PlugIns` & `Watch` extensions, and sends tiered expiration reminders (`48h`, `36h`, `12h`, `0h`). |
| **Pre-Flight Inspector & Log Doctor** | Inspect entitlements, Bundle IDs, extensions, and App ID costs before signing, plus plain-English troubleshooting for signing/pairing errors. |

---

## Platform Support

| Platform | Architecture / OS | Requirements | Signing Engine |
| :--- | :--- | :--- | :--- |
| **macOS** | Universal (`arm64` Apple Silicon + `x86_64` Intel) on **macOS 15 Sequoia+** | Optional: Xcode (only for Xcode Automatic Provisioning mode) | Embedded Anisette + Xcode `xcodebuild` + `zsign` |
| **Windows** | **Windows 10 / 11 (x64)** | **Apple Devices** (or iTunes) + **Bonjour** for USB / Apple TV discovery | Built-in Anisette v4 + `zsign.exe` |
| **Targets** | **tvOS 14+**, **iOS 14+**, **iPadOS 14+** | Same local Wi-Fi subnet (enable **Developer Mode** on iOS/iPadOS 16+) | 3 active apps / 10 App IDs per 7d on free Apple ID |

---

## Installation

### macOS

**Homebrew (Recommended):**
```bash
brew install --cask nonenoobgamer-lab/beamipa/beamipa
```

**Manual Installer (`.dmg`):**
1. Download **`BeamIPA-1.22.dmg`** from **[beamipa.app](https://beamipa.app)** or the **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Open the `.dmg` and drag **BeamIPA.app** into **Applications**.
3. If macOS Gatekeeper warns on first launch, right-click **BeamIPA.app → Open**, or allow it in **System Settings → Privacy & Security**.

### Windows (`x64`)

1. Download **`BeamIPA-Windows-1.22.0-x64-setup.exe`** (installer) or **`BeamIPA-Windows-1.22.0-x64-portable.zip`** (portable) from **[beamipa.app](https://beamipa.app)** or **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Run **BeamIPA Setup** (or extract the portable zip and open `BeamIPA.exe`).
3. Install **Apple Devices** (Microsoft Store) or iTunes + **Bonjour**, then run the built-in **Readiness** check inside BeamIPA.

---

## Quick Start

### 1. Pair Your Device
- **Apple TV (Wi-Fi):** Open **Settings → Remotes and Devices → Remote App and Devices**, click **Scan** (or **Pair by IP**) in BeamIPA, and enter the 4-digit TV PIN.
- **iPhone / iPad:** Enable **Settings → Privacy & Security → Developer Mode** (iOS/iPadOS 16+), connect via USB once, tap **Trust**, then use USB or Wi-Fi wirelessly.

### 2. Choose a Signing Method
- **Option A — Apple ID + Anisette (Mac & Windows):** Sign in with your Apple ID (2FA supported) and test/select an Anisette server in **Settings → Anisette**.
- **Option B — Xcode Automatic Provisioning (macOS):** Sign into **Xcode → Settings → Accounts**, connect your device once to register its UDID, then choose **Xcode** + your Keychain certificate in **Settings → Provisioning**.

### 3. Sideload & Refresh
- **Local `.ipa`:** Drag and drop any `.ipa` onto BeamIPA (or click **Import .ipa**) and click **Sign & Install**.
- **From GitHub:** Click **From GitHub**, paste any repo URL (`owner/repo`), and click **Fetch, Sign & Install**. Link the repo to receive **Out of date** badges and one-click **Update IPA**.
- **From Your Phone (Web Queue):** Sign into **[beamipa.app/account](https://beamipa.app/account)**, queue any repo or `.ipa` URL from **[beamipa.app/install](https://beamipa.app/install)** or **[beamipa.app/feeds](https://beamipa.app/feeds)**, and BeamIPA pulls and beams it automatically when your desktop app is online.
- **7-Day Refreshes & Linked Apps:** Click **Refresh** before a 7-day certificate expires to re-sign in place without losing app data, or click **Link .ipa** on apps previously sideloaded elsewhere.

---

## Architecture Pipeline

1. **Discovery & Pairing (`usbmuxd` + CoreDevice):** Detects USB and network-paired devices using Apple CoreDevice / `devicectl` and `usbmuxd` pairing records.
2. **Pre-Flight Inspection & Patching:** Unpacks the `.ipa`, reads `Info.plist`, strips nested `PlugIns/` and `Watch/` extensions when needed to preserve weekly App ID slots, and rewrites team-scoped bundle identifiers.
3. **Provisioning & Identity Generation:** Handles GrandSlam (SRP-6a) authentication via Anisette (or invokes `xcodebuild -allowProvisioningUpdates` in Xcode mode) to register App IDs/devices and fetch `.mobileprovision` profiles.
4. **Signing & Wireless Deployment (`zsign` + `idevice`):** Embeds provisioning profiles, signs Mach-O binaries & resources, and streams the app directly over Wi-Fi or USB.
5. **Local State & Account Sync:** Stores local app/expiration tracking in SwiftData, with optional account sync for devices, signed IPA countdown alerts, cloud presets, AltStore feeds, and the Web Install Queue.

---

## What's New

### v1.22 (`macOS 1.22` & `Windows 1.22.0`)
- **Automatic Web-to-Desktop Install Queue:** Queue GitHub `.ipa` repos, direct `.ipa` URLs, or AltStore feeds from any browser on `beamipa.app` (`/account`, `/install`, `/feeds`) and pull automatically in BeamIPA on macOS and Windows.
- **In-App Web Queue Banner & Live Status Sync:** One-click **Beam Queue** / **Skip** controls with automatic `beaming`, `completed`, and `failed` status sync back to your web dashboard.

### v1.21 (`macOS 1.21` & `Windows 1.21.0`)
- **Pre-Flight IPA Inspector:** Inspect entitlements, bundle ID, minimum OS, extensions, and estimated App ID slot usage before signing.
- **Cloud Feeds & Presets Sync:** Sync custom AltStore feeds, bundle/patch presets, and App ID usage snapshots with your `beamipa.app` account.
- **7-Day Expiry Alerts & Log Doctor:** Automated expiry alerts plus plain-English signing/pairing error explanations.

<details>
<summary><strong>Earlier Releases (v1.0 – v1.3)</strong></summary>

- **v1.3:** Build `.ipa` directly from GitHub Xcode source/patcher repos (Pro), native in-app auto-updater & relaunch, toolbar hover tooltips.
- **v1.2:** Mandatory release update gate, **Install Xcode in Mac App Store** shortcut, accurate out-of-date GitHub release detection.
- **v1.1:** **From GitHub** repo fetching, cached app matching, **Link Repo** & **Update IPA**, built-in **Help & Setup Guide**, sideloading progress bar, and menu bar companion.
- **v1.0:** Initial Apple Silicon macOS release with wireless/USB discovery, Apple ID + Anisette v3, Xcode Automatic Provisioning, and Personal Team guardrails.

</details>

---

## Troubleshooting & Resources

| Issue / Topic | Quick Fix | Full Guide |
| :--- | :--- | :--- |
| **Apple TV Not Showing Up** | Ensure Mac/PC & Apple TV are on the same subnet (no guest isolation), or use **Pair by IP**. | [Apple TV Pairing](https://beamipa.app/help) |
| **3-App Personal Team Limit** | Remove an unused sideloaded app on the device or refresh in place instead of installing a 4th. | [Personal Team Limits](https://beamipa.app/troubleshooting) |
| **Xcode "No Devices" Error** | Connect device to Xcode once (**Window → Devices and Simulators**) or switch to **Apple ID + Anisette**. | [Troubleshooting](https://beamipa.app/troubleshooting) |
| **Inspect `.ipa` Locally** | Check Bundle ID, extensions (`PlugIns`/`Watch`), and SHA-256 right in your browser (zero upload). | [Pre-Flight Inspector](https://beamipa.app/install) |

---

## Support & Community

- **Bug Reports & Feature Requests:** [GitHub Issues](https://github.com/nonenoobgamer-lab/BeamIPA/issues) *(please include OS version, target device/OS, signing method, and exact error text)*
- **Questions & Community Help:** [GitHub Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions) or [beamipa.app/support](https://beamipa.app/support)
- **Changelog:** [beamipa.app/changelog](https://beamipa.app/changelog)

<div align="center">

If BeamIPA saves you time sideloading, consider supporting ongoing development:

<a href="https://buymeacoffee.com/nonenoobgamerlab">
  <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support%20BeamIPA-ffdd00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=000000" alt="Buy Me a Coffee" />
</a>

</div>
