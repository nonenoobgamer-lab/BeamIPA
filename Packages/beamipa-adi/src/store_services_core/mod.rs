//! StoreServicesCore FFI backend — the [`ADIProxy`] implementation that drives
//! Apple's `libCoreADI.so` / `libstoreservicescore.so`.
//!
//! ## Platform reality (harvested facts, 2026-12-15)
//!
//! `libstoreservicescore.so` (Apple Music APK v4.9.6.1447, arm64-v8a) has
//! `DT_NEEDED` entries for **libmediaplatform.so, libCoreFoundation.so,
//! libc++_shared.so, liblog.so, libandroid.so, libz.so, libdl.so, libc.so,
//! libm.so** — it is an *Android* library and only loads in an Android (or
//! NDK-system-libraries-present Linux ARM64) environment. `libCoreADI.so`
//! links only libc and exports exactly three symbols: `JNI_OnLoad`,
//! `cvu8io98wun` (120 B) and `vdfut768ig` (873,032 B) — its internals are
//! stripped/obfuscated. The two libraries do **not** link each other.
//!
//! Consequence: the runtime target for this backend is Android ARM64 (where
//! the consumer extracts the two `.so` files from the Apple Music APK at
//! first launch into `<data_dir>/lib/arm64-v8a/`). On desktop platforms the
//! constructor fails with an explicit, actionable error — matching the
//! consumer's `BackendMode::Auto` design (native macOS AuthKit path first,
//! this backend as fallback).
//!
//! ## Symbol table + call plan
//!
//! [`ffi::INTERFACE_SYMBOLS`] is a curated extract of the harvested table
//! (full regeneration procedure in README.md §Symbol table). The anisette
//! call plan, reconstructed from the fact surface:
//!
//! 1. `FairPlayData::FairPlayData(const unsigned char*, unsigned int)` — wrap
//!    the `adi.pb` blob.
//! 2. `FairPlay::anisetteRequest(unsigned long, shared_ptr<FairPlayData>&,
//!    shared_ptr<FairPlayData>&)` — the request; the `unsigned long` is
//!    presumed the action/protocol selector (**VERIFY**).
//! 3. `FairPlayData::bytes()` / `length()` — read back otp/mid.
//! 4. Provisioning path: `FairPlay::setFileDirectoryPath` /
//!    `RequestContext::setFairPlayDirectoryPath` (internal log strings show
//!    `ADISetProvisioningPath` and `ADISetAndroidID` steps).
//! 5. Machine identity: `DeviceGUID::configure(s, s, u32, bool)` — FairPlay
//!    fields F1–F4 + hashed ANDROID_ID (per its own log strings).
//! 6. Action dispatch: `AnisetteProtocolAction(string, shared_ptr<Data>,
//!    [AnisetteProtocolVersion])` with `_provisionWithContext` /
//!    `_syncMachineWithContext` internals ("Unknown action: {0}" log).
//!
//! Steps 1–3 require constructing NDK libc++ objects (`shared_ptr`,
//! `std::__ndk1::basic_string`) from Rust — ABI-fragile and **not yet
//! runtime-verified**, so the operation bindings in [`ffi`] resolve the
//! entries and then return an explicit, actionable error instead of making
//! unverifiable ABI calls that could crash the host app. The validation
//! procedure that closes this gap is README.md §Validation.

use std::collections::HashMap;
use std::fs;
use std::marker::PhantomData;
use std::path::{Path, PathBuf};

use crate::adi_proxy::{
    ADIProxy, AdisError, OtpData, ProvisioningStart, SessionId, IDENTIFIER_LENGTH,
};

pub mod elf_loader;
pub mod ffi;
pub mod posix_shims;

/// Bookkeeping for an in-flight provisioning session.
#[derive(Debug, Clone)]
struct SessionState {
    #[allow(dead_code)]
    ds_id: String,
    #[allow(dead_code)]
    spim_len: usize,
    /// Library-side handle, if the binding layer ever returns one.
    lib_handle: Option<u64>,
}

/// The StoreServicesCore-backed [`ADIProxy`] implementation.
///
/// The lifetime parameter exists because the consumer stores providers as
/// `StoreServicesCoreADIProxy<'static>` in its warm-provider map; all fields
/// are owned, so any instantiation (including `'static`) is constructible.
pub struct StoreServicesCoreADIProxy<'a> {
    _marker: PhantomData<&'a ()>,
    data_dir: PathBuf,
    prov_dir: PathBuf,
    /// `None` in detached/test mode (no libraries loaded).
    bindings: Option<ffi::CoreAdiBindings>,
    device_identifier: Option<String>,
    local_user_uuid: String,
    serial_number: String,
    sessions: HashMap<SessionId, SessionState>,
    next_session: SessionId,
}

impl StoreServicesCoreADIProxy<'static> {
    /// Create a provider rooted at the consumer's data dir + identity dir.
    ///
    /// Mirrors the consumer's call site:
    /// `StoreServicesCoreADIProxy::with_custom_provisioning_path(&data_buf, &prov_buf)`
    /// where `data_buf` is the server data dir (libraries expected under
    /// `lib/arm64-v8a/`) and `prov_buf` is the per-identity provisioning dir
    /// (holding `identifier` + `adi.pb`).
    pub fn with_custom_provisioning_path(
        data_dir: &Path,
        prov_dir: &Path,
    ) -> Result<StoreServicesCoreADIProxy<'static>, AdisError> {
        fs::create_dir_all(prov_dir).map_err(|e| {
            AdisError::msg(format!(
                "cannot create provisioning dir {}: {e}",
                prov_dir.display()
            ))
        })?;

        #[cfg(target_arch = "aarch64")]
        let arch_dir = "arm64-v8a";
        #[cfg(target_arch = "x86_64")]
        let arch_dir = "x86_64";

        let lib_dir = data_dir.join("lib").join(arch_dir);
        let bindings = ffi::CoreAdiBindings::load(&lib_dir)?;
        ffi::adi_set_provisioning_path(&bindings, prov_dir)?;

        Ok(Self {
            _marker: PhantomData,
            data_dir: data_dir.to_path_buf(),
            prov_dir: prov_dir.to_path_buf(),
            bindings: Some(bindings),
            device_identifier: None,
            local_user_uuid: String::new(),
            // Matches the consumer's IdentityProfile default serial.
            serial_number: "0".to_string(),
            sessions: HashMap::new(),
            next_session: 1,
        })
    }

    /// Detached constructor for unit tests (no library loading).
    #[cfg(test)]
    fn detached(data_dir: &Path, prov_dir: &Path) -> Self {
        let _ = fs::create_dir_all(prov_dir);
        Self {
            _marker: PhantomData,
            data_dir: data_dir.to_path_buf(),
            prov_dir: prov_dir.to_path_buf(),
            bindings: None,
            device_identifier: None,
            local_user_uuid: String::new(),
            serial_number: "0".to_string(),
            sessions: HashMap::new(),
            next_session: 1,
        }
    }
}

impl<'a> StoreServicesCoreADIProxy<'a> {
    /// Set the device identifier string (`X-Mme-Device-Id`).
    ///
    /// The consumer's engine calls this (Result-returning) right after
    /// construction, before the identity is used.
    pub fn set_device_identifier(&mut self, id: String) -> Result<(), AdisError> {
        if id.trim().is_empty() {
            return Err(AdisError::msg(
                "device identifier must not be empty".to_string(),
            ));
        }
        if let Some(ref bindings) = self.bindings {
            if id.len() < IDENTIFIER_LENGTH {
                return Err(AdisError::msg(format!(
                    "device identifier must be at least {IDENTIFIER_LENGTH} characters"
                )));
            }
            ffi::adi_set_android_id(bindings, &id.as_bytes()[..IDENTIFIER_LENGTH])?;
        }
        self.device_identifier = Some(id);
        Ok(())
    }

    pub fn set_provisioning_path(&self, path: &Path) -> Result<(), AdisError> {
        if let Some(ref bindings) = self.bindings {
            ffi::adi_set_provisioning_path(bindings, path)?;
        }
        Ok(())
    }

    /// Set the local-user UUID string (`X-Apple-I-MD-LU`).
    ///
    /// Unit-returning to match the consumer's bare call site.
    pub fn set_local_user_uuid(&mut self, uuid: String) {
        self.local_user_uuid = uuid;
    }

    fn identifier_path(&self) -> PathBuf {
        self.prov_dir.join("identifier")
    }

    fn adi_pb_path(&self) -> PathBuf {
        self.prov_dir.join("adi.pb")
    }

    fn identifier_bytes(&self) -> Result<[u8; IDENTIFIER_LENGTH], AdisError> {
        let path = self.identifier_path();
        let mut buf = [0u8; IDENTIFIER_LENGTH];
        let mut f = fs::File::open(&path).map_err(|e| {
            AdisError::msg(format!(
                "cannot read device identifier {}: {e}",
                path.display()
            ))
        })?;
        use std::io::Read;
        f.read_exact(&mut buf).map_err(|e| {
            AdisError::msg(format!(
                "identifier file {} must be exactly {IDENTIFIER_LENGTH} bytes: {e}",
                path.display()
            ))
        })?;
        Ok(buf)
    }

    fn require_device_identifier(&self) -> Result<String, AdisError> {
        self.device_identifier.clone().ok_or_else(|| {
            AdisError::msg(
                "device identifier not set — call set_device_identifier() before use".to_string(),
            )
        })
    }

    fn bindings_or_err(&self, op: &str) -> Result<&ffi::CoreAdiBindings, AdisError> {
        self.bindings.as_ref().ok_or_else(|| {
            AdisError::msg(format!(
                "{op}: ADI bindings not loaded (no libraries at {})",
                self.data_dir
                    .join("lib")
                    .join("arm64-v8a")
                    .display()
            ))
        })
    }
}

impl<'a> ADIProxy for StoreServicesCoreADIProxy<'a> {
    /// Provisioning-state contract: the identity's `adi.pb` exists and is
    /// non-empty. (The consumer's engine independently gates on the same
    /// file via `ResolvedIdentity.adi_pb_exists`; a library-side query would
    /// need the unverified FairPlay bindings — see module docs.)
    fn is_machine_provisioned(&mut self, ds_id: &str) -> bool {
        if let Some(ref bindings) = self.bindings {
            ffi::adi_is_provisioned(bindings, ds_id)
        } else {
            match fs::metadata(self.adi_pb_path()) {
                Ok(m) => m.len() > 0,
                Err(_) => false,
            }
        }
    }

    fn request_otp(&mut self, ds_id: &str) -> Result<OtpData, AdisError> {
        let identifier = self.identifier_bytes()?;
        let _device_id = self.require_device_identifier()?;
        let bindings = self.bindings_or_err("request_otp")?;
        let adi_pb = fs::read(self.adi_pb_path()).unwrap_or_default();
        ffi::adi_request_otp(bindings, ds_id, &identifier, &adi_pb)
    }

    fn get_local_user_uuid(&self) -> String {
        self.local_user_uuid.clone()
    }

    fn get_serial_number(&self) -> String {
        self.serial_number.clone()
    }

    fn get_device_identifier(&self) -> String {
        self.device_identifier.clone().unwrap_or_default()
    }

    fn start_provisioning(
        &mut self,
        ds_id: &str,
        spim: &[u8],
    ) -> Result<ProvisioningStart, AdisError> {
        let identifier = self.identifier_bytes()?;
        let bindings = self.bindings_or_err("start_provisioning")?;
        let (cpim, lib_handle) = ffi::adi_start_provisioning(bindings, ds_id, &identifier, spim)?;
        let session = self.next_session;
        self.next_session = self.next_session.wrapping_add(1);
        self.sessions.insert(
            session,
            SessionState {
                ds_id: ds_id.to_string(),
                spim_len: spim.len(),
                lib_handle,
            },
        );
        Ok(ProvisioningStart { cpim, session })
    }

    fn destroy_provisioning_session(&mut self, session: SessionId) -> Result<(), AdisError> {
        let state = self.sessions.remove(&session).ok_or_else(|| {
            AdisError::msg(format!("unknown provisioning session {session}"))
        })?;
        if let (Some(bindings), Some(native_sid)) = (&self.bindings, state.lib_handle) {
            ffi::adi_destroy_session(bindings, native_sid as u32)?;
        }
        Ok(())
    }

    fn end_provisioning(
        &mut self,
        session: SessionId,
        ptm: &[u8],
        tk: &[u8],
    ) -> Result<(), AdisError> {
        let state = self
            .sessions
            .get(&session)
            .ok_or_else(|| AdisError::msg(format!("unknown provisioning session {session}")))?
            .clone();
        let identifier = self.identifier_bytes()?;
        let bindings = self.bindings_or_err("end_provisioning")?;
        ffi::adi_end_provisioning(bindings, state.lib_handle, &identifier, ptm, tk)?;
        self.sessions.remove(&session);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct TempDir(PathBuf);
    impl TempDir {
        fn new(name: &str) -> Self {
            let dir = std::env::temp_dir().join(format!(
                "beamipa_adi_test_{name}_{}",
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
    }
    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn detached_provider(t: &TempDir) -> StoreServicesCoreADIProxy<'static> {
        StoreServicesCoreADIProxy::detached(&t.0, &t.0.join("identities").join("default"))
    }

    #[test]
    fn identifier_roundtrip_and_validation() {
        let t = TempDir::new("ident");
        let mut p = detached_provider(&t);
        let prov = t.0.join("identities").join("default");
        fs::create_dir_all(&prov).unwrap();

        // Missing identifier → explicit error.
        let err = p.request_otp("-2").unwrap_err();
        assert!(err.message.contains("identifier"), "got: {}", err.message);

        // Wrong size → explicit error.
        fs::write(prov.join("identifier"), [0u8; 8]).unwrap();
        let err = p.request_otp("-2").unwrap_err();
        assert!(err.message.contains("16"), "got: {}", err.message);

        // Right size, but detached (no bindings) → bindings error, not crash.
        fs::write(prov.join("identifier"), [7u8; 16]).unwrap();
        let err = p.request_otp("-2").unwrap_err();
        assert!(
            err.message.contains("bindings not loaded") || err.message.contains("device identifier"),
            "got: {}",
            err.message
        );
    }

    #[test]
    fn provisioning_state_follows_adi_pb() {
        let t = TempDir::new("state");
        let mut p = detached_provider(&t);
        let prov = t.0.join("identities").join("default");

        assert!(!p.is_machine_provisioned("-2"));
        fs::create_dir_all(&prov).unwrap();
        fs::write(prov.join("adi.pb"), b"").unwrap();
        assert!(!p.is_machine_provisioned("-2"), "empty adi.pb must not count");
        fs::write(prov.join("adi.pb"), b"fake-adi").unwrap();
        assert!(p.is_machine_provisioned("-2"));
    }

    #[test]
    fn setters_and_getters() {
        let t = TempDir::new("getters");
        let mut p = detached_provider(&t);
        assert_eq!(p.get_serial_number(), "0");
        assert_eq!(p.get_local_user_uuid(), "");
        assert_eq!(p.get_device_identifier(), "");

        assert!(p.set_device_identifier("   ".to_string()).is_err());
        p.set_device_identifier("12345678-90AB-CDEF-1234-567890ABCDEF".to_string()).unwrap();
        p.set_local_user_uuid("ABCDEF0123456789".to_string());
        assert_eq!(
            p.get_device_identifier(),
            "12345678-90AB-CDEF-1234-567890ABCDEF"
        );
        assert_eq!(p.get_local_user_uuid(), "ABCDEF0123456789");
    }

    #[test]
    fn session_lifecycle_rejects_unknown_ids() {
        let t = TempDir::new("sessions");
        let mut p = detached_provider(&t);
        // Detached → start_provisioning fails on bindings, but unknown-session
        // handling is still exercisable:
        assert!(p.destroy_provisioning_session(99).is_err());
        assert!(p.end_provisioning(99, &[], &[]).is_err());
    }
}
