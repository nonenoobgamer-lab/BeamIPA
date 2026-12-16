//! `adi-validate <lib_dir>` — resolution diagnostic for the StoreServicesCore
//! FFI backend.
//!
//! Usage:
//!   cargo run --bin adi-validate -- <data_dir>
//!   (expects <data_dir>/lib/arm64-v8a/{libCoreADI.so,libstoreservicescore.so})
//!
//! Prints which harvested symbols resolve against the real libraries — the
//! first step of the runtime-validation procedure (README §Validation).

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let data_dir = match args.first() {
        Some(d) => std::path::PathBuf::from(d),
        None => {
            eprintln!("usage: adi-validate <data_dir>");
            eprintln!("  (expects <data_dir>/lib/arm64-v8a/*.so)");
            std::process::exit(2);
        }
    };
    let lib_dir = data_dir.join("lib").join("arm64-v8a");
    match beamipa_adi::store_services_core::ffi::CoreAdiBindings::validate(&lib_dir) {
        Ok(report) => {
            println!("{report}");
            println!("\nvalidation result: libraries loaded + symbols resolved.");
            println!("next: run the on-device call-plan validation (README §Validation).");
        }
        Err(e) => {
            eprintln!("validation failed: {}", e.message);
            std::process::exit(1);
        }
    }
}
