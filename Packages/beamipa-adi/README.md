# beamipa-adi — Clean-Room ADI Proxy & In-Process ELF64 StoreServicesCore Loader

A standalone, dual-licensed (`MIT OR Apache-2.0`) Rust crate providing the `ADIProxy` interface and an in-process ELF64 loader + POSIX/Bionic ABI bridge for Apple's `libCoreADI.so` / `libstoreservicescore.so` (extracted at runtime from Apple's public Apple Music Android APK).

## Highlights
- **Zero third-party copyleft or vendored `omnisette` / `android-loader` code:** Contains only `libc` and `rand` dependencies.
- **In-process ELF64 loader (`store_services_core::elf_loader`):** Parses ELF64 `PT_LOAD` segments, resolves 16 KB Apple Silicon W^X boundary alignment shifts on macOS `aarch64`, resolves `.gnu.hash` / `.dynsym` exports, applies `.rela.*` relocations (`aarch64` & `x86_64`), and supports nested `dlopen`/`dlsym`/`dlclose`.
- **Cross-platform POSIX/Bionic ABI bridge (`store_services_core::posix_shims`):** Translates Bionic `stat`, `timeval`, `open` flags, `__errno`, `__system_property_get`, `arc4random`, and file/memory calls on both **macOS (`aarch64` / `x86_64`)** (`mmap`/`mprotect`) and **Windows (`x86_64`)** (`VirtualAlloc`/`VirtualProtect` + `sysv64` ABI).
- **Complete runtime ADI C-entry bindings (`store_services_core::ffi`):** Binds and invokes `kq56gsgHG6`, `Sph98paBcz`, `nf92ngaK92`, `p435tmhbla`, `tn46gtiuhw`, `fy34trz2st`, `uv5t6nhkui`, `rsegvyrt87`, `aslgmuibau`, `jk24uiwqrg`, and `qi864985u0`.

## Integration
```toml
beamipa-adi = { path = "../Packages/beamipa-adi", default-features = false, features = ["async"] }
```

## Diagnostics & Tests
```bash
cargo test
cargo run --bin adi-validate -- "$HOME/Library/Application Support/AirSign/anisette"
```

Verified on macOS (`9/9` unit/integration tests pass; `adi-validate` loads both libraries and resolves `93` symbols: `54/54` C entries + `39/39` interface symbols) and cross-checked on `x86_64-pc-windows-msvc`.

## License
Dual-licensed under [MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE).
