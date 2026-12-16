//! # beamipa-adi
//!
//! Clean-room replacement for the vendored `omnisette` dependency used by the
//! `anisette-v4` crate (AnisetteV4): an ADI (Anisette Device Identity) proxy
//! interface plus a StoreServicesCore FFI backend that dlopen()s Apple's
//! `libCoreADI.so` / `libstoreservicescore.so` (Android arm64-v8a, extracted
//! from the public Apple Music APK at first launch).
//!
//! ## Provenance (read this before touching anything)
//!
//! - The interface spec was derived **exclusively** from the consumer's own
//!   call sites (`AnisetteV4/src/{provisioner,engine,identity}.rs`), reviewed
//!   read-only on 2026-12-15. That code is proprietary to its author; the
//!   trait surface below is whatever those call sites require to compile.
//! - **No code** was copied from `SideStore/apple-private-apis` (MPL-2.0),
//!   `Dadoum/anisette-v3-server` (unlicensed), `SideStore/omnisette-server`
//!   (unlicensed), `fdkevin0/anisette-server-rs` (GPL-2.0), or any AGPL source.
//! - C symbol names harvested from Apple's publicly distributed binaries
//!   (`nm -D` on the two `.so` files from the public Apple Music APK v4.9.6.1447)
//!   are interface facts, not expression — see `store_services_core::ffi`.
//! - Protocol reference consulted: `seifreed/ipakeep` (MIT) — see README.
//!
//! ## Integration (one line in the consumer's Cargo.toml)
//!
//! ```toml
//! omnisette = { package = "beamipa-adi", path = "../beamipa-adi", default-features = false, features = ["async"] }
//! ```
//!
//! Module paths mirror the original (`adi_proxy`, `store_services_core`) so no
//! consumer `use` statements change.

pub mod adi_proxy;
pub mod store_services_core;

pub use adi_proxy::{
    ADIProxy, AdisError, OtpData, ProvisioningStart, SessionId, DS_ID, IDENTIFIER_LENGTH,
};
pub use store_services_core::StoreServicesCoreADIProxy;
