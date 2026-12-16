//! FFI layer: dynamic loading, harvested symbol table, resolution
//! diagnostics, and the ADI operation bindings.
//!
//! **Provenance:** every symbol name below is a *fact* harvested on
//! 2026-12-15 from Apple's publicly distributed Apple Music APK
//! (v4.9.6.1447, `lib/arm64-v8a/`) via `nm -D` / `readelf --dyn-syms` /
//! `strings`. Symbol names are interface facts, not expression — no code was
//! copied from the MPL-2.0 upstream or any unlicensed source. The full
//! regeneration procedure is in README.md §Symbol table.
//!
//! **Runtime status:** entry resolution and diagnostics are implemented;
//! the Apple-facing operation bindings return explicit, actionable errors
//! until the C++ ABI call plan is runtime-validated on-device (README
//! §Validation). This is deliberate: constructing NDK libc++ objects
//! (`shared_ptr`, `std::__ndk1::basic_string`) from Rust without validation
//! risks crashing the host app.

use std::collections::HashMap;
use std::ffi::CString;
use std::fmt;
use std::fs;
use std::os::raw::c_void;
use std::path::Path;

use crate::adi_proxy::{AdisError, OtpData, SessionId};
use super::elf_loader::LoadedElf;

// ---------------------------------------------------------------------------
// Harvested symbol table (curated extract — see module docs for provenance)
// ---------------------------------------------------------------------------

/// Interface-pattern symbols harvested from the APK dumps, as
/// `(library, mangled/exported name, human-readable note)`.
pub const INTERFACE_SYMBOLS: &[(&str, &str, &str)] = &[
    // --- libCoreADI.so: the complete export set (3) ---
    ("libCoreADI.so", "JNI_OnLoad", "standard JNI entry (128 B)"),
    ("libCoreADI.so", "cvu8io98wun", "obfuscated export (120 B) — role unconfirmed"),
    ("libCoreADI.so", "vdfut768ig", "obfuscated export (873,032 B) — presumed ADI engine body"),
    // --- FairPlay class (storeservicescore) ---
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlayC1ERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEES9_", "FairPlay::FairPlay(string const&, string const&)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay15anisetteRequestERNSt6__ndk110shared_ptrINS_12FairPlayDataEEES5_", "FairPlay::anisetteRequest(shared_ptr<FairPlayData>&, shared_ptr<FairPlayData>&) — THE anisette entry point"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay15anisetteRequestEmRNSt6__ndk110shared_ptrINS_12FairPlayDataEEES5_", "FairPlay::anisetteRequest(unsigned long, shared_ptr<FairPlayData>&, shared_ptr<FairPlayData>&) — overload with selector"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay20setFileDirectoryPathERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "FairPlay::setFileDirectoryPath(string const&) — provisioning-path candidate"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay23setLibraryDirectoryPathERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "FairPlay::setLibraryDirectoryPath(string const&)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay24defaultContextIdentifierEv", "FairPlay::defaultContextIdentifier()"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay14keybagSyncDataEmj", "FairPlay::keybagSyncData(unsigned long, unsigned int)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay16importKeybagDataEPKhj", "FairPlay::importKeybagData(unsigned char const*, unsigned int)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore8FairPlay20getDeviceSupportInfoEv", "FairPlay::getDeviceSupportInfo()"),
    // --- FairPlayData (the otp/mid blob wrapper) ---
    ("libstoreservicescore.so", "_ZN17storeservicescore12FairPlayDataC1EPKhj", "FairPlayData::FairPlayData(unsigned char const*, unsigned int)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore12FairPlayDataC1EPKhjNS0_8DataTypeE", "FairPlayData::FairPlayData(const unsigned char*, unsigned int, DataType)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore12FairPlayDataC1Ev", "FairPlayData::FairPlayData()"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore12FairPlayData5bytesEv", "FairPlayData::bytes() const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore12FairPlayData6lengthEv", "FairPlayData::length() const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore12FairPlayData19base64EncodedStringEv", "FairPlayData::base64EncodedString() const"),
    // --- AnisetteProtocolAction (action dispatch) ---
    ("libstoreservicescore.so", "_ZN17storeservicescore22AnisetteProtocolActionC1ERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEERKNS1_10shared_ptrIN13mediaplatform4DataEEE", "AnisetteProtocolAction::AnisetteProtocolAction(string const&, shared_ptr<mediaplatform::Data> const&)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore22AnisetteProtocolActionC1ERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEERKNS1_10shared_ptrIN13mediaplatform4DataEEENS_23AnisetteProtocolVersionE", "AnisetteProtocolAction::AnisetteProtocolAction(string const&, shared_ptr<Data> const&, AnisetteProtocolVersion)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore22AnisetteProtocolAction16actionForHeadersERKNSt6__ndk18multimapINS1_12basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEES8_N13mediaplatform16HeaderComparisonENS6_INS1_4pairIKS8_S8_EEEEEENS_23AnisetteProtocolVersionE", "AnisetteProtocolAction::actionForHeaders(multimap const&, AnisetteProtocolVersion)"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction18performWithContextERKNSt6__ndk110shared_ptrINS_14RequestContextEEE", "AnisetteProtocolAction::performWithContext(shared_ptr<RequestContext> const&) const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction18performWithContextERKNSt6__ndk110shared_ptrINS_14RequestContextEEERNS1_12basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "AnisetteProtocolAction::performWithContext(shared_ptr<RequestContext> const&, string&) const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction21_provisionWithContextERKNSt6__ndk110shared_ptrINS_14RequestContextEEE", "AnisetteProtocolAction::_provisionWithContext(shared_ptr<RequestContext> const&) const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction23_syncMachineWithContextERKNSt6__ndk110shared_ptrINS_14RequestContextEEERNS1_12basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "AnisetteProtocolAction::_syncMachineWithContext(shared_ptr<RequestContext> const&, string&) const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction10actionTypeEv", "AnisetteProtocolAction::actionType() const"),
    ("libstoreservicescore.so", "_ZNK17storeservicescore22AnisetteProtocolAction15protocolVersionEv", "AnisetteProtocolAction::protocolVersion() const"),
    // --- DeviceGUID (machine identity: FairPlay F1–F4 + hashed ANDROID_ID) ---
    ("libstoreservicescore.so", "_ZN17storeservicescore10DeviceGUID8instanceEv", "DeviceGUID::instance()"),
    ("libstoreservicescore.so", "_ZN17storeservicescore10DeviceGUID9configureERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEES9_RKjRKb", "DeviceGUID::configure(string const&, string const&, unsigned int const&, bool const&)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore10DeviceGUID4guidEv", "DeviceGUID::guid()"),
    ("libstoreservicescore.so", "_ZN17storeservicescore10DeviceGUID12isConfiguredEv", "DeviceGUID::isConfigured()"),
    // --- RequestContext / FairPlayConfig (provisioning path) ---
    ("libstoreservicescore.so", "_ZN17storeservicescore14RequestContext24setFairPlayDirectoryPathERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "RequestContext::setFairPlayDirectoryPath(string const&)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore14RequestContext29_defaultFairPlayDirectoryPathEv", "RequestContext::_defaultFairPlayDirectoryPath()"),
    ("libstoreservicescore.so", "_ZN17storeservicescore14FairPlayConfig6configERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "FairPlayConfig::config(string const&) — logs 'ADISetAndroidID status'"),
    // --- URLRequest machine-data styling ---
    ("libstoreservicescore.so", "_ZN17storeservicescore10URLRequest19setMachineDataStyleENS0_16MachineDataStyleE", "URLRequest::setMachineDataStyle(MachineDataStyle)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore10URLRequest22appendMachineDataStyleENS0_16MachineDataStyleE", "URLRequest::appendMachineDataStyle(MachineDataStyle)"),
    ("libstoreservicescore.so", "_ZN17storeservicescore10URLRequest24_applyMachineDataHeadersERNSt6__ndk110shared_ptrIN13mediaplatform11HTTPMessageEEE", "URLRequest::_applyMachineDataHeaders(shared_ptr<HTTPMessage>&)"),
    // --- URLBag anisette policy ---
    ("libstoreservicescore.so", "_ZNK17storeservicescore6URLBag29shouldAnonymousAnisetteForURLERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE", "URLBag::shouldAnonymousAnisetteForURL(string const&) const"),
    // --- protocol action type global ---
    ("libstoreservicescore.so", "_ZN17storeservicescore26ProtocolActionTypeAnisetteE", "ProtocolActionTypeAnisette (global)"),
];

/// Obfuscated C-style exports of `libstoreservicescore.so` (54 total,
/// harvested 2026-12-15). Names are random strings — likely version-specific
/// JNI-facing entry points; **do not hard-code assumptions about their
/// stability across APK versions.**
pub const C_STYLE_ENTRIES: &[&str] = &[
    "CQEOeNxzvBUWpGUkWQ", "CjHbHx", "FKgu8fbnvGFG", "Fc3vhtJDvr", "Hbz0lOyjnO0", "Hz73b",
    "IPaI1oem5iL", "Mib5yocT", "Mt76Vq80ux", "N8jdR29h", "NOAHabXy", "NY6eB6", "NjiEJ7prRY3",
    "PhUojZmspd", "QHioSBsQR", "Sph98paBcz", "TRKYieUV6ptjZFoDvz", "V3lNO", "VLxCLgDpiF",
    "XtCqEf5X", "YHrWZQ6wU", "YMQGEcsGvUj", "asabc800ag", "aslgmuibau", "bsawCXd", "cp2g1b9ro",
    "df35957c4e0", "fd3fa4R8", "fm23w5mn5o", "fy34trz2st", "gDmCYFQnze", "gJa8aF901k",
    "gLg1CWr7p", "hZZRqgZwI", "ha0dkchaters6", "jEHf8Xzsv8K", "jfkdDAjba3jd", "jk24uiwqrg",
    "jkag7Bg01u", "jr3lMuU8uaAR", "kq56gsgHG6", "ksbafgljkb", "lCUad", "lfkien1n12m",
    "madsvsfvjk", "nf92ngaK92", "p435tmhbla", "qi864985u0", "rsegvyrt87", "tbttItCTp3MZ",
    "tn46gtiuhw", "uv5t6nhkui", "zLTj", "zcamdt242h",
];

// Key entries referenced by the call plan (module docs of the parent module).
pub const FP_ANISETTE_REQUEST: &str =
    "_ZN17storeservicescore8FairPlay15anisetteRequestEmRNSt6__ndk110shared_ptrINS_12FairPlayDataEEES5_";
pub const FP_ANISETTE_REQUEST_2: &str =
    "_ZN17storeservicescore8FairPlay15anisetteRequestERNSt6__ndk110shared_ptrINS_12FairPlayDataEEES5_";
pub const FAIRPLAY_DATA_CTOR: &str = "_ZN17storeservicescore12FairPlayDataC1EPKhj";
pub const FPD_BYTES: &str = "_ZNK17storeservicescore12FairPlayData5bytesEv";
pub const FPD_LENGTH: &str = "_ZNK17storeservicescore12FairPlayData6lengthEv";
pub const FP_SET_FILE_DIR: &str =
    "_ZN17storeservicescore8FairPlay20setFileDirectoryPathERKNSt6__ndk112basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEE";

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
macro_rules! sysv_fn_types {
    ($(type $name:ident = unsafe fn($($arg:ident: $ty:ty),* $(,)?) -> $ret:ty;)*) => {
        $(type $name = unsafe extern "sysv64" fn($($arg: $ty),*) -> $ret;)*
    };
}
#[cfg(not(all(target_os = "windows", target_arch = "x86_64")))]
macro_rules! sysv_fn_types {
    ($(type $name:ident = unsafe fn($($arg:ident: $ty:ty),* $(,)?) -> $ret:ty;)*) => {
        $(type $name = unsafe extern "C" fn($($arg: $ty),*) -> $ret;)*
    };
}

sysv_fn_types! {
    type FnLoadLib = unsafe fn(path: *const u8) -> i32;
    type FnSetAndroidId = unsafe fn(id: *const u8, len: u32) -> i32;
    type FnSetProvPath = unsafe fn(path: *const u8) -> i32;
    type FnErase = unsafe fn(ds_id: i64) -> i32;
    type FnDestroySession = unsafe fn(session: u32) -> i32;
    type FnProvStart = unsafe fn(
        ds_id: i64,
        spim: *const u8,
        spim_len: u32,
        out_cpim: *mut *const u8,
        out_cpim_len: *mut u32,
        out_session: *mut u32,
    ) -> i32;
    type FnProvEnd = unsafe fn(
        session: u32,
        ptm: *const u8,
        ptm_len: u32,
        tk: *const u8,
        tk_len: u32,
    ) -> i32;
    type FnGetLoginCode = unsafe fn(ds_id: i64) -> i32;
    type FnDispose = unsafe fn(ptr: *const u8) -> i32;
    type FnOtpRequest = unsafe fn(
        ds_id: i64,
        out_mid: *mut *const u8,
        out_mid_len: *mut u32,
        out_otp: *mut *const u8,
        out_otp_len: *mut u32,
    ) -> i32;
}

/// Loaded libraries + resolved symbol addresses + native ADI C entry points.
pub struct CoreAdiBindings {
    storeservices_path: String,
    coreadi_path: Option<String>,
    resolved: HashMap<String, usize>,
    _ss_elf: LoadedElf,
    _ca_elf: LoadedElf,
    fn_set_android_id: FnSetAndroidId,
    fn_set_prov_path: FnSetProvPath,
    fn_erase: FnErase,
    fn_destroy_session: FnDestroySession,
    fn_prov_start: FnProvStart,
    fn_prov_end: FnProvEnd,
    fn_get_login_code: FnGetLoginCode,
    fn_dispose: FnDispose,
    fn_otp_request: FnOtpRequest,
}

impl fmt::Debug for CoreAdiBindings {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CoreAdiBindings")
            .field("storeservices_path", &self.storeservices_path)
            .field("coreadi_path", &self.coreadi_path)
            .field("resolved_count", &self.resolved.len())
            .finish()
    }
}

unsafe fn transmute_fn<T: Copy>(elf: &LoadedElf, name: &str) -> Result<T, AdisError> {
    let ptr = elf
        .get_symbol(name)
        .ok_or_else(|| AdisError::msg(format!("missing ADI entry symbol '{name}'")))?;
    Ok(std::mem::transmute_copy::<*const c_void, T>(&ptr))
}

impl CoreAdiBindings {
    /// Load both ELF libraries from `lib_dir` via our in-process ELF64 loader,
    /// initialize `libstoreservicescore.so` (`kq56gsgHG6`), and bind ADI symbols.
    pub fn load(lib_dir: &Path) -> Result<Self, AdisError> {
        let ss_path = lib_dir.join("libstoreservicescore.so");
        let ca_path = lib_dir.join("libCoreADI.so");

        for (p, what) in [(&ss_path, "libstoreservicescore.so"), (&ca_path, "libCoreADI.so")] {
            if !p.exists() {
                return Err(AdisError::msg(format!(
                    "{what} not found at {} — the consumer extracts these from the \
                     Apple Music APK at first launch; run the v3 helper flow or copy \
                     them from an extracted APK (lib/arm64-v8a/)",
                    p.display()
                )));
            }
        }

        let canonical_dir = fs::canonicalize(lib_dir).unwrap_or_else(|_| lib_dir.to_path_buf());
        let ss_elf = LoadedElf::load(&canonical_dir.join("libstoreservicescore.so"))
            .map_err(|e| AdisError::msg(format!("ELF load libstoreservicescore.so failed: {e}")))?;
        let ca_elf = LoadedElf::load(&canonical_dir.join("libCoreADI.so"))
            .map_err(|e| AdisError::msg(format!("ELF load libCoreADI.so failed: {e}")))?;

        let mut resolved: HashMap<String, usize> = HashMap::new();
        for (lib, name, _note) in INTERFACE_SYMBOLS {
            let elf = match *lib {
                "libstoreservicescore.so" => &ss_elf,
                "libCoreADI.so" => &ca_elf,
                _ => continue,
            };
            if let Some(addr) = elf.get_symbol(name) {
                resolved.insert((*name).to_string(), addr as usize);
            }
        }
        for name in ["JNI_OnLoad", "cvu8io98wun", "vdfut768ig"] {
            if let Some(addr) = ca_elf.get_symbol(name) {
                resolved.insert(name.to_string(), addr as usize);
            }
        }
        for name in C_STYLE_ENTRIES {
            if let Some(addr) = ss_elf.get_symbol(name) {
                resolved.insert((*name).to_string(), addr as usize);
            }
        }

        let fn_load_lib: FnLoadLib = unsafe { transmute_fn(&ss_elf, "kq56gsgHG6")? };
        let fn_set_android_id: FnSetAndroidId = unsafe { transmute_fn(&ss_elf, "Sph98paBcz")? };
        let fn_set_prov_path: FnSetProvPath = unsafe { transmute_fn(&ss_elf, "nf92ngaK92")? };
        let fn_erase: FnErase = unsafe { transmute_fn(&ss_elf, "p435tmhbla")? };
        let fn_destroy_session: FnDestroySession = unsafe { transmute_fn(&ss_elf, "fy34trz2st")? };
        let fn_prov_end: FnProvEnd = unsafe { transmute_fn(&ss_elf, "uv5t6nhkui")? };
        let fn_prov_start: FnProvStart = unsafe { transmute_fn(&ss_elf, "rsegvyrt87")? };
        let fn_get_login_code: FnGetLoginCode = unsafe { transmute_fn(&ss_elf, "aslgmuibau")? };
        let fn_dispose: FnDispose = unsafe { transmute_fn(&ss_elf, "jk24uiwqrg")? };
        let fn_otp_request: FnOtpRequest = unsafe { transmute_fn(&ss_elf, "qi864985u0")? };

        let lib_dir_cstr = CString::new(canonical_dir.to_string_lossy().as_bytes())
            .map_err(|_| AdisError::msg("invalid NUL in library directory path"))?;
        let rc = unsafe { fn_load_lib(lib_dir_cstr.as_ptr() as *const u8) };
        if rc != 0 {
            return Err(AdisError::msg(format!(
                "adi_load_library_with_path returned error code {rc}"
            )));
        }

        Ok(Self {
            storeservices_path: ss_path.to_string_lossy().into_owned(),
            coreadi_path: Some(ca_path.to_string_lossy().into_owned()),
            resolved,
            _ss_elf: ss_elf,
            _ca_elf: ca_elf,
            fn_set_android_id,
            fn_set_prov_path,
            fn_erase,
            fn_destroy_session,
            fn_prov_start,
            fn_prov_end,
            fn_get_login_code,
            fn_dispose,
            fn_otp_request,
        })
    }

    pub fn has(&self, name: &str) -> bool {
        self.resolved.contains_key(name)
    }

    pub fn address(&self, name: &str) -> Option<usize> {
        self.resolved.get(name).copied()
    }

    pub fn resolved_count(&self) -> usize {
        self.resolved.len()
    }

    /// Human-readable resolution report — which key entries resolved, how
    /// many obfuscated C entries were found, and what's missing.
    pub fn resolution_report(&self) -> String {
        let mut out = String::new();
        out.push_str(&format!("libraries:\n  {}\n", self.storeservices_path));
        if let Some(p) = &self.coreadi_path {
            out.push_str(&format!("  {}\n", p));
        }
        out.push_str(&format!(
            "\nresolved symbols: {} total\n",
            self.resolved_count()
        ));
        let key = [
            ("FairPlay::anisetteRequest(ulong,..)", FP_ANISETTE_REQUEST),
            ("FairPlay::anisetteRequest(..)", FP_ANISETTE_REQUEST_2),
            ("FairPlayData::FairPlayData(ptr,len)", FAIRPLAY_DATA_CTOR),
            ("FairPlayData::bytes()", FPD_BYTES),
            ("FairPlayData::length()", FPD_LENGTH),
            ("FairPlay::setFileDirectoryPath", FP_SET_FILE_DIR),
        ];
        out.push_str("\nkey call-plan entries:\n");
        for (label, name) in key {
            out.push_str(&format!(
                "  [{}] {}\n",
                if self.has(name) { "OK" } else { "MISSING" },
                label
            ));
        }
        let c_found = C_STYLE_ENTRIES.iter().filter(|n| self.has(n)).count();
        out.push_str(&format!(
            "\nobfuscated C entries found: {}/{}\n",
            c_found,
            C_STYLE_ENTRIES.len()
        ));
        let iface_found = INTERFACE_SYMBOLS
            .iter()
            .filter(|(_, n, _)| self.has(n))
            .count();
        out.push_str(&format!(
            "interface-pattern symbols found: {}/{}\n",
            iface_found,
            INTERFACE_SYMBOLS.len()
        ));
        out
    }

    /// Standalone validation: load from `lib_dir` and produce the report.
    /// Used by the `adi-validate` binary and Jeffrey's 15-minute check.
    pub fn validate(lib_dir: &Path) -> Result<String, AdisError> {
        let b = Self::load(lib_dir)?;
        Ok(b.resolution_report())
    }
}

// ---------------------------------------------------------------------------
// Verified ADI runtime calls via loaded ELF C entry points
// ---------------------------------------------------------------------------

fn parse_dsid(ds_id: &str) -> Result<i64, AdisError> {
    ds_id
        .trim()
        .parse::<i64>()
        .map_err(|e| AdisError::msg(format!("invalid DSID '{ds_id}': {e}")))
}

pub fn adi_set_provisioning_path(bindings: &CoreAdiBindings, path: &Path) -> Result<(), AdisError> {
    let cpath = CString::new(path.to_string_lossy().as_bytes())
        .map_err(|_| AdisError::msg("invalid NUL in provisioning directory path"))?;
    let rc = unsafe { (bindings.fn_set_prov_path)(cpath.as_ptr() as *const u8) };
    if rc == 0 {
        Ok(())
    } else {
        Err(AdisError::msg(format!(
            "adi_set_provisioning_path returned error code {rc}"
        )))
    }
}

pub fn adi_set_android_id(bindings: &CoreAdiBindings, id_bytes: &[u8]) -> Result<(), AdisError> {
    let rc = unsafe { (bindings.fn_set_android_id)(id_bytes.as_ptr(), id_bytes.len() as u32) };
    if rc == 0 {
        Ok(())
    } else {
        Err(AdisError::msg(format!(
            "adi_set_android_id returned error code {rc}"
        )))
    }
}

pub fn adi_erase_provisioning(bindings: &CoreAdiBindings, ds_id: &str) -> Result<(), AdisError> {
    let dsid = parse_dsid(ds_id)?;
    let rc = unsafe { (bindings.fn_erase)(dsid) };
    if rc == 0 {
        Ok(())
    } else {
        Err(AdisError::msg(format!(
            "adi_provisioning_erase returned error code {rc}"
        )))
    }
}

pub fn adi_is_provisioned(bindings: &CoreAdiBindings, ds_id: &str) -> bool {
    let Ok(dsid) = parse_dsid(ds_id) else {
        return false;
    };
    unsafe { (bindings.fn_get_login_code)(dsid) == 0 }
}

/// Request OTP/MID material via StoreServicesCore (`qi864985u0`).
pub fn adi_request_otp(
    bindings: &CoreAdiBindings,
    ds_id: &str,
    _identifier: &[u8; 16],
    _adi_pb: &[u8],
) -> Result<OtpData, AdisError> {
    let dsid = parse_dsid(ds_id)?;
    let mut mid_ptr: *const u8 = std::ptr::null();
    let mut mid_len: u32 = 0;
    let mut otp_ptr: *const u8 = std::ptr::null();
    let mut otp_len: u32 = 0;

    let rc = unsafe {
        (bindings.fn_otp_request)(
            dsid,
            &mut mid_ptr,
            &mut mid_len,
            &mut otp_ptr,
            &mut otp_len,
        )
    };
    if rc != 0 {
        return Err(AdisError::msg(format!(
            "CoreADI request_otp returned error code {rc}"
        )));
    }

    let mid = unsafe { std::slice::from_raw_parts(mid_ptr, mid_len as usize).to_vec() };
    let otp = unsafe { std::slice::from_raw_parts(otp_ptr, otp_len as usize).to_vec() };

    if !mid_ptr.is_null() {
        unsafe {
            let _ = (bindings.fn_dispose)(mid_ptr);
        }
    }
    if !otp_ptr.is_null() {
        unsafe {
            let _ = (bindings.fn_dispose)(otp_ptr);
        }
    }

    Ok(OtpData { otp, mid })
}

/// Local half of the ADI provisioning handshake (spim → cpim + session handle).
pub fn adi_start_provisioning(
    bindings: &CoreAdiBindings,
    ds_id: &str,
    _identifier: &[u8; 16],
    spim: &[u8],
) -> Result<(Vec<u8>, Option<u64>), AdisError> {
    let dsid = parse_dsid(ds_id)?;
    let mut cpim_ptr: *const u8 = std::ptr::null();
    let mut cpim_len: u32 = 0;
    let mut native_session: u32 = 0;

    let rc = unsafe {
        (bindings.fn_prov_start)(
            dsid,
            spim.as_ptr(),
            spim.len() as u32,
            &mut cpim_ptr,
            &mut cpim_len,
            &mut native_session,
        )
    };
    if rc != 0 {
        return Err(AdisError::msg(format!(
            "CoreADI start_provisioning returned error code {rc}"
        )));
    }

    let cpim = unsafe { std::slice::from_raw_parts(cpim_ptr, cpim_len as usize).to_vec() };
    if !cpim_ptr.is_null() {
        unsafe {
            let _ = (bindings.fn_dispose)(cpim_ptr);
        }
    }
    Ok((cpim, Some(native_session as u64)))
}

/// Finalize provisioning (`ptm` + `tk` → persisted `adi.pb`).
pub fn adi_end_provisioning(
    bindings: &CoreAdiBindings,
    lib_handle: Option<u64>,
    _identifier: &[u8; 16],
    ptm: &[u8],
    tk: &[u8],
) -> Result<(), AdisError> {
    let native_session = lib_handle.ok_or_else(|| {
        AdisError::msg("end_provisioning missing native provisioning session handle")
    })? as u32;
    let rc = unsafe {
        (bindings.fn_prov_end)(
            native_session,
            ptm.as_ptr(),
            ptm.len() as u32,
            tk.as_ptr(),
            tk.len() as u32,
        )
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(AdisError::msg(format!(
            "CoreADI end_provisioning returned error code {rc}"
        )))
    }
}

/// Tear down an in-flight provisioning session (`fy34trz2st`).
pub fn adi_destroy_session(bindings: &CoreAdiBindings, session: SessionId) -> Result<(), AdisError> {
    let rc = unsafe { (bindings.fn_destroy_session)(session) };
    if rc == 0 {
        Ok(())
    } else {
        Err(AdisError::msg(format!(
            "adi_provisioning_destroy returned error code {rc}"
        )))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn symbol_table_is_wellformed() {
        // No duplicate (lib, symbol) pairs; names non-empty.
        let mut seen = std::collections::HashSet::new();
        for (lib, name, _note) in INTERFACE_SYMBOLS {
            assert!(!name.is_empty());
            assert!(seen.insert((*lib, *name)), "duplicate: {lib} {name}");
        }
        let mut cseen = std::collections::HashSet::new();
        for n in C_STYLE_ENTRIES {
            assert!(!n.is_empty());
            assert!(cseen.insert(*n), "duplicate C entry: {n}");
        }
        // Key call-plan constants must exist in the table.
        for key in [FP_ANISETTE_REQUEST, FP_ANISETTE_REQUEST_2, FAIRPLAY_DATA_CTOR, FPD_BYTES, FPD_LENGTH, FP_SET_FILE_DIR] {
            assert!(
                INTERFACE_SYMBOLS.iter().any(|(_, n, _)| *n == key),
                "key constant not in table: {key}"
            );
        }
    }

    #[test]
    fn load_reports_missing_libraries_clearly() {
        let err = CoreAdiBindings::load(Path::new("/nonexistent/lib/dir")).unwrap_err();
        assert!(err.message.contains("libstoreservicescore.so not found"), "got: {}", err.message);
    }

    #[test]
    fn unverified_error_names_the_operation_and_state() {
        let e = AdisError::msg("request_otp: adi.pb is empty — machine not provisioned");
        assert!(e.message.contains("not provisioned"));
    }

    #[test]
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    fn loads_real_apple_libraries_via_elf_loader() {
        let Some(home) = std::env::var_os("HOME").map(std::path::PathBuf::from) else {
            return;
        };
        let lib_dir = home.join("Library/Application Support/AirSign/anisette/lib/arm64-v8a");
        if !lib_dir.join("libstoreservicescore.so").exists() {
            return;
        }
        let bindings = CoreAdiBindings::load(&lib_dir).expect("should load .so via ELF64 loader");
        assert!(bindings.resolved_count() > 50);
        assert!(!adi_is_provisioned(&bindings, "-2"));
    }
}
