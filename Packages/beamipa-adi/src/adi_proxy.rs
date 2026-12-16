//! ADI (Anisette Device Identity) proxy interface + protocol constants.
//!
//! Clean-room re-implementation. The trait surface below is derived **solely**
//! from the consumer's call sites in `AnisetteV4` (`provisioner.rs`,
//! `engine.rs`, `identity.rs`), reviewed read-only on 2026-12-15: every method
//! signature here is the minimal shape those call sites require. No code was
//! copied from the MPL-2.0 upstream (`SideStore/apple-private-apis`) or any
//! unlicensed source — see the crate-level docs in `lib.rs`.
//!
//! Items marked **VERIFY** are inferences from the consumer's code or
//! ecosystem convention; each needs a one-time confirmation against runtime
//! behavior (procedure in README.md §Validation).

/// Length of the raw device identifier in bytes.
///
/// **Proven, not inferred:** the consumer stores the identifier as
/// `[u8; IDENTIFIER_LENGTH]` and passes it to `uuid::Uuid::from_bytes`, which
/// requires exactly 16 bytes; the consumer's own test suite writes `[7u8; 16]`
/// into the `identifier` file and asserts the metadata length equals
/// `IDENTIFIER_LENGTH`.
pub const IDENTIFIER_LENGTH: usize = 16;

/// DSID used for machine-level ADI operations.
///
/// **VERIFY (high confidence):** the consumer's native macOS fallback requests
/// OTP headers with DSID `"-2"` (`retrieveOTPHeadersForDSID:@"-2"` in
/// `native_macos.rs`), matching the ecosystem's machine/device DSID
/// convention. Confirm against the original vendored constant or runtime
/// behavior before production use.
pub const DS_ID: &str = "-2";

/// One-time-password material for a single Apple authentication request.
///
/// Maps to the `X-Apple-I-MD` (otp) and `X-Apple-I-MD-M` (mid) header values.
/// Derived from the consumer's `provisioner.rs`, which base64-encodes both
/// fields immediately after `request_otp`.
#[derive(Debug, Clone)]
pub struct OtpData {
    /// `X-Apple-I-MD` payload bytes.
    pub otp: Vec<u8>,
    /// `X-Apple-I-MD-M` (machine id) payload bytes.
    pub mid: Vec<u8>,
}

/// Opaque handle for an in-flight ADI provisioning session.
///
/// The consumer only ever passes back whatever `start_provisioning` returned
/// (to `end_provisioning` / `destroy_provisioning_session`); it never
/// constructs or inspects one. Any movable integer handle satisfies the
/// call sites; `u32` keeps it Copy-friendly, which the consumer's error paths
/// (early `return Err(...)` after using the session) rely on.
pub type SessionId = u32;

/// Result of the local half of an ADI provisioning handshake.
///
/// Derived from the consumer's `provisioner.rs`: `cpim` is base64-encoded into
/// the `midFinishProvisioning` request body; `session` is carried through to
/// `end_provisioning` / `destroy_provisioning_session`.
#[derive(Debug, Clone)]
pub struct ProvisioningStart {
    /// `cpim` payload bytes for the finish-provisioning request.
    pub cpim: Vec<u8>,
    /// Session handle for the remaining provisioning steps.
    pub session: SessionId,
}

/// Error type for ADI operations.
///
/// The consumer only ever formats this with Display (`{e}`) inside its own
/// error mapping, so a single string-carrying type satisfies every call site.
#[derive(Debug, Clone)]
pub struct AdisError {
    /// Human-readable description.
    pub message: String,
}

impl AdisError {
    /// Build an error from anything string-like.
    pub fn msg(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
        }
    }
}

impl std::fmt::Display for AdisError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for AdisError {}

/// The ADI proxy interface the consumer drives.
///
/// Method shapes are forced by the consumer's call sites:
/// - `is_machine_provisioned` returns a bare `bool` (used in `if !...`).
/// - `request_otp` / `start_provisioning` errors are only Display-formatted.
/// - `get_*` return owned `String`s (inserted directly into `HashMap<String, String>`
///   and `reqwest::header::HeaderValue::from_str`).
/// - `destroy_provisioning_session`'s result is discarded (`let _ = ...`).
///
/// Implementors: [`crate::store_services_core::StoreServicesCoreADIProxy`]
/// (FFI into Apple's libraries); the consumer's test suite substitutes its own
/// mock backend and never touches this trait's FFI side.
pub trait ADIProxy {
    /// Whether machine-level ADI provisioning state already exists for `ds_id`
    /// (the consumer gates `adi.pb` existence + provisioning flow on this).
    fn is_machine_provisioned(&mut self, ds_id: &str) -> bool;

    /// Request fresh OTP/MID material for `ds_id`.
    fn request_otp(&mut self, ds_id: &str) -> Result<OtpData, AdisError>;

    /// Local-user UUID string sent as `X-Apple-I-MD-LU`.
    ///
    /// The consumer overrides this via `set_local_user_uuid` before first use.
    fn get_local_user_uuid(&self) -> String;

    /// Serial number string sent as `X-Apple-I-SRL-NO`.
    fn get_serial_number(&self) -> String;

    /// Device identifier string sent as `X-Mme-Device-Id`.
    ///
    /// The consumer overrides this via `set_device_identifier` before first use.
    fn get_device_identifier(&self) -> String;

    /// Local half of the ADI provisioning handshake: feed in the `spim` blob
    /// from Apple's `midStartProvisioning` response, get back `cpim` (for the
    /// `midFinishProvisioning` request) and a session handle.
    fn start_provisioning(
        &mut self,
        ds_id: &str,
        spim: &[u8],
    ) -> Result<ProvisioningStart, AdisError>;

    /// Tear down an in-flight provisioning session.
    fn destroy_provisioning_session(&mut self, session: SessionId) -> Result<(), AdisError>;

    /// Finalize provisioning with the `ptm` / `tk` blobs from Apple's
    /// `midFinishProvisioning` response.
    fn end_provisioning(
        &mut self,
        session: SessionId,
        ptm: &[u8],
        tk: &[u8],
    ) -> Result<(), AdisError>;
}
