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
  <a href="https://github.com/nonenoobgamer-lab/BeamIPA-Core">
    <img src="https://img.shields.io/badge/Open%20Core-MIT%20(BeamIPA--Core)-38bdf8?style=for-the-badge&logo=github&labelColor=0b1220" alt="Open Core MIT License" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/Desktop%20Apps-Proprietary-818cf8?style=for-the-badge&labelColor=0b1220" alt="Desktop Apps Proprietary License" />
  </a>
  <img src="https://img.shields.io/badge/macOS-15%2B%20Universal-818cf8?style=for-the-badge&logo=apple&logoColor=white&labelColor=0b1220" alt="macOS 15+ Universal" />
  <img src="https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-0ea5e9?style=for-the-badge&logo=windows&logoColor=white&labelColor=0b1220" alt="Windows 10/11 x64" />
</p>

**[Website](https://beamipa.app)** · **[Download Latest](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)** · **[Open Core Repo (MIT)](https://github.com/nonenoobgamer-lab/BeamIPA-Core)** · **[Setup Guides](https://beamipa.app/help)** · **[Security & Notices](https://beamipa.app/security#open-core)** · **[Troubleshooting](https://beamipa.app/troubleshooting)** · **[Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions)**

</div>

---

## Licensing & Open-Core Architecture

BeamIPA combines proprietary macOS and Windows desktop distributions with a **separate, MIT-licensed open-core repository**:

| Component | Repository | License | Contents |
| :--- | :--- | :--- | :--- |
| **BeamIPA Open Core** | **[nonenoobgamer-lab/BeamIPA-Core](https://github.com/nonenoobgamer-lab/BeamIPA-Core)** | **MIT** *(packages `MIT OR Apache-2.0`)* | Clean-room Rust `beamipa-adi` (`ADIProxy` + ELF64 loader + POSIX/Bionic ABI bridge), `BeamIPACore` Swift signing/pairing/catalog framework + `beamipa-cli`, and `Scripts/build-deps.sh`. |
| **BeamIPA macOS & Windows Releases** | **[nonenoobgamer-lab/BeamIPA](https://github.com/nonenoobgamer-lab/BeamIPA)** *(this repo)* | **[Proprietary / All Rights Reserved](LICENSE)** | Prebuilt macOS Universal (`.dmg`) & Windows x64 (`.exe` / `.zip`) installers, desktop UIs, built-in `AnisetteV4` runtime, Pro suite (`GitHubIPABuilder`, `ProIPACustomizer` v2, Encrypted `.p12` Vault, App Backups, Batch Beam, Crash Logs/Syslog & Mach-O Preflight), IPA Store, App Stacks, Web Queue, and `beamipa.app`. Governed by **[beamipa.app/terms](https://beamipa.app/terms)**. |
| **Bundled Third-Party Engines** | Listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) | **MIT / Apache-2.0** | `zsign` (MIT), `idevice` / `idevice-ffi` (MIT), `OpenSSL 3.4.0` (Apache-2.0). |

---

## Overview

**BeamIPA** is a desktop sideloading utility for **macOS** and **Windows** built to make **Apple TV (tvOS)**, **iPhone (iOS)**, and **iPad (iPadOS)** sideloading fast, predictable, and easy to maintain over a free 7-day Personal Team window.

| Capability | Details |
| :--- | :--- |
| **Apple TV First-Class Support** | Wireless LAN / CoreDevice discovery + **Pair by IP** with on-screen 4-digit Apple TV PIN pairing out of the box. |
| **Dual Signing Backends** | **Apple ID + Built-in Anisette v4** (macOS & Windows, powered by [`beamipa-adi`](https://github.com/nonenoobgamer-lab/BeamIPA-Core), zero Xcode needed) or **Xcode Automatic Provisioning** (macOS Keychain). |
| **Web-to-Desktop Install Queue** | Queue GitHub `.ipa` repos, direct `.ipa` URLs, or AltStore feeds from your phone on **[beamipa.app](https://beamipa.app/install)** — pulled automatically by your desktop app. |
| **GitHub Repo Linking & Updates** | Paste any GitHub repo or `.git` URL to fetch `.ipa` releases, detect outdated installs, and beam updates in place. |
| **Personal Team Guardrails** | Tracks Apple's 3-app active device cap and 10 App IDs / 7-day limit, strips `PlugIns` & `Watch` extensions, and sends tiered expiration reminders (`48h`, `36h`, `12h`, `0h`). |
| **Pre-Flight Inspector & Log Doctor** | Inspect FairPlay encryption (`cryptid`), CPU slices, CydiaSubstrate/ElleKit links, entitlements, Bundle IDs, and device `.ips`/syslog logs, plus clickable troubleshooting pills (`beamipa.app/troubleshooting`). |
| **Pro Power Suite** | App Data Backup & Restore across re-signs, IPA Customizer v2 (`.deb` unpacker, 120Hz unlock, Min OS clamp, patched `.ipa` export), Encrypted `.p12` Vault & Burner Apple ID Switcher, Batch Beam to multiple devices, Quiet Hours, and webhooks. |

---

## Platform Support & Installation

| Platform | Architecture / OS | Requirements | Signing Engine |
| :--- | :--- | :--- | :--- |
| **macOS** | Universal (`arm64` Apple Silicon + `x86_64` Intel) on **macOS 15 Sequoia+** | Optional: Xcode (only for Xcode Automatic Provisioning mode) | Built-in Anisette v4 (`beamipa-adi`) + `xcodebuild` + `zsign` |
| **Windows** | **Windows 10 / 11 (x64)** | **Apple Devices** (or iTunes) + **Bonjour** for USB / Apple TV discovery | Built-in Anisette v4 (`beamipa-adi`) + `zsign.exe` |
| **Targets** | **tvOS 14+**, **iOS 14+**, **iPadOS 14+** | Same local Wi-Fi subnet (enable **Developer Mode** on iOS/iPadOS 16+) | 3 active apps / 10 App IDs per 7d on free Apple ID |

### macOS

**Homebrew (Recommended):**
```bash
brew install --cask nonenoobgamer-lab/beamipa/beamipa
```

**Manual Installer (`.dmg`):**
1. Download **`BeamIPA-1.34.dmg`** from **[beamipa.app](https://beamipa.app)** or the **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Open the `.dmg` and drag **BeamIPA.app** into **Applications**.
3. If macOS Gatekeeper warns on first launch, right-click **BeamIPA.app → Open**, or allow it in **System Settings → Privacy & Security**.

### Windows (`x64`)

1. Download **`BeamIPA-Windows-1.34.0-x64-setup.exe`** (installer) or **`BeamIPA-Windows-1.34.0-x64-portable.zip`** (portable) from **[beamipa.app](https://beamipa.app)** or **[Latest Release](https://github.com/nonenoobgamer-lab/BeamIPA/releases/latest)**.
2. Run **BeamIPA Setup** (or extract the portable zip and open `BeamIPA.exe`).
3. Install **Apple Devices** (Microsoft Store) or iTunes + **Bonjour**, then run the built-in **Readiness** check inside BeamIPA.

---

## Quick Start

1. **Pair Your Device:** Open **Settings → Remotes and Devices → Remote App and Devices** on Apple TV and enter the 4-digit PIN via **Scan** or **Pair by IP** (for iPhone/iPad, enable **Developer Mode**, connect via USB once, tap **Trust**).
2. **Choose a Signing Method:** Sign in with **Apple ID + Anisette** (macOS & Windows), or select your Keychain certificate under **Settings → Provisioning** on macOS.
3. **Sideload & Refresh:** Drop an `.ipa`, click **From GitHub**, or queue from **[beamipa.app](https://beamipa.app/install)**; click **Refresh** or let background Day 5 Auto-Refresh keep apps active before expiration.

---

## What's New

### v1.34 (`macOS 1.34` & `Windows 1.34.0`)
- **Live Auto-Resign Lead Window Updates (Pro):** Adjusting your Refresh Lead Window (`6h–144h`) immediately updates app row countdowns, urgency colors, footer rule labels, and background scheduler thresholds across macOS (`1.34`) & Windows (`1.34.0`).
- **Synced Sign-Alert Reminder Emails:** App expiry email reminders and `beamipa.app/account` alert timing now use your configured lead window instead of a fixed 36h/48h cutoff.

### v1.33 (`macOS 1.33` & `Windows 1.33.0`)
- **App Data Backup & Restore (Pro):** Back up and restore app `/Documents` and non-cache `/Library` data over `house_arrest` AFC across 7-day re-signs or Apple ID switches, with optional automatic backup before re-sign.
- **IPA Customizer v2 (Pro):** Extract `.dylib` tweaks directly from Debian `.deb` packages, clamp `MinimumOSVersion`, unlock 120Hz ProMotion (`CADisableMinimumFrameDuration*`), and export patched `.ipa` bundles without immediately beaming.
- **Encrypted `.p12` Vault & Burner Switcher (Pro):** Zero-knowledge `PBKDF2-HMAC-SHA256` + `AES-256-GCM` cloud vault synced between macOS and Windows for `.p12` certs, `.mobileprovision` profiles, saved burner Apple IDs, custom feeds, and webhook URLs—plus 1-click Apple ID switching.
- **Multi-Device Batch Beam, Quiet Hours & Webhooks (Pro):** Beam an `.ipa` to multiple paired devices at once, schedule Quiet Hours & custom auto-refresh lead times, and send Discord/Slack/JSON auto-refresh webhooks.
- **Live Crash Logs, Syslog & Mach-O Preflight (Pro):** Check `.ipa` FairPlay encryption (`cryptid`), CPU slices, and CydiaSubstrate/ElleKit dependencies pre-install, and inspect live device `.ips`/`.crash` reports and syslog streams.

### v1.32 (`macOS 1.32` & `Windows 1.32.0`)
- **Two-Step Apple TV 6-Digit PIN Pairing:** Connects to Apple TV RemotePairing first so your Apple TV displays its live 6-digit PIN, then prompts and submits it interactively—eliminating `missing server proof in SRP response` errors across macOS (`1.32`) & Windows (`1.32.0`).
- **Session-Expired (`1100`) & Team ID Auto-Resolution:** Automatically clears expired Apple ID sessions on `(1100)` so you can re-authenticate cleanly, and resolves Team IDs before Xcode provisioning profile generation.
- **Localized `-22410` Anisette Rotation:** Rotates across Anisette servers on GrandSlam `-22410` failures across all locales.

### v1.31 (`macOS 1.31` & `Windows 1.31.0`)
- **Windows Anisette Rotation & `X-Apple-I-MD-LU` Fallback:** Adds SHA-256 local-user digest fallback and 5-attempt rotation across `-22411`, `-22421`, `-36607`, and `HTTP 503` without skipping Anisette v3 pool mirrors (`Windows 1.31.0`).
- **App-Specific Password Pre-Check:** Warns inline when a `xxxx-xxxx-xxxx-xxxx` App-Specific Password is entered before contacting Apple GrandSlam (`macOS 1.31` & `Windows 1.31.0`).
- **Seamless Sign-In Prompt Before Signing:** Opens Apple ID sign-in cleanly when unauthenticated across desktop entrypoints without logging `no_auth` signing errors.

### v1.30 (`macOS 1.30` & `Windows 1.30.0`)
- **macOS `-22411` Anisette Rotation & `X-Apple-I-MD-LU` Fix:** Rotates away from rejected native/local Anisette providers when Apple GrandSlam returns `-22411` and synthesizes deterministic SHA-256 `X-Apple-I-MD-LU` digests when omitted.
- **Windows Apple TV Manual-Pairing Discovery Fix:** Browses `_remotepairing-manual-pairing._tcp.local.` with service-priority port selection and IP merging instead of connecting to Companion Link ports (`49152`), resolving `device socket io failed`.
- **Automatic mDNS Port Recovery & 6-Digit PIN Validation:** Re-probes live RemotePairing ports automatically on socket I/O failures and validates 6-digit Apple TV PINs safely without panics.

### v1.29 (`macOS 1.29` & `Windows 1.29.0`)
- **In-Depth Error Code Telemetry & Dev Portal Exception Stream:** Automatically reports PII-scrubbed exceptions, operations, and extracted raw error codes across macOS & Windows.
- **Clickable Error Code Troubleshooting Pills:** Error banners and modal sheets display clickable `BEAM-*` pills opening their exact anchored section on **[beamipa.app/troubleshooting](https://beamipa.app/troubleshooting)**.
- **Separate Open-Core Repository ([BeamIPA-Core](https://github.com/nonenoobgamer-lab/BeamIPA-Core)) & Explicit Dual Licensing:** Both macOS & Windows distributions carry proprietary licenses while MIT open-core modules live separately in `BeamIPA-Core`.

### v1.28 (`macOS 1.28` & `Windows 1.28.0`)
- **Separate Open-Core Repository ([BeamIPA-Core](https://github.com/nonenoobgamer-lab/BeamIPA-Core)):** Publishes clean-room `Packages/beamipa-adi`, `Packages/BeamIPACore`, `beamipa-cli`, and `Scripts/build-deps.sh` under the **MIT License** in its own dedicated repo, cross-linked with the main BeamIPA distributions and [beamipa.app](https://beamipa.app/security#open-core).
- **Clean-Room Anisette v4 Runtime (`beamipa-adi`):** Replaces vendored third-party ADI loader/proxy code on both macOS and Windows with our clean-room Rust ELF64 loader, POSIX/Bionic ABI bridge, and `ADIProxy`.
- **Banned Provisioning Profile Detection & Recovery:** Detects Apple Personal Team provisioning profile bans and directs users to clean burner Apple ID or manual `.p12` / `.mobileprovision` signing.

<details>
<summary><strong>Full Release Archive</strong></summary>

See the complete cross-platform changelog at **[beamipa.app/changelog](https://beamipa.app/changelog)** and all release binaries/checksums under **[Releases](https://github.com/nonenoobgamer-lab/BeamIPA/releases)**.

</details>

---

## Troubleshooting & Support

- **Bug Reports & Feature Requests:** [GitHub Issues](https://github.com/nonenoobgamer-lab/BeamIPA/issues) *(include OS version, target device/OS, signing method, and exact error code)*
- **Troubleshooting & Error Codes:** [beamipa.app/troubleshooting](https://beamipa.app/troubleshooting)
- **Questions & Community Help:** [GitHub Discussions](https://github.com/nonenoobgamer-lab/BeamIPA/discussions) or [beamipa.app/support](https://beamipa.app/support)
- **Open-Core Source & CLI:** [nonenoobgamer-lab/BeamIPA-Core](https://github.com/nonenoobgamer-lab/BeamIPA-Core) (**MIT License**)
- **Desktop License:** [LICENSE](LICENSE) (**Proprietary — All Rights Reserved**, governed by [beamipa.app/terms](https://beamipa.app/terms)) · [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

<div align="center">

<a href="https://buymeacoffee.com/nonenoobgamerlab">
  <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Support%20BeamIPA-ffdd00?style=for-the-badge&logo=buy-me-a-coffee&logoColor=000000" alt="Buy Me a Coffee" />
</a>

</div>
