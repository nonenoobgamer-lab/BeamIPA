#!/usr/bin/env bash
#
# AirSign Phase 1 Native Dependency Builder
# Builds static OpenSSL 3, universal zsign (C++), and universal idevice (Rust FFI) into Vendor/.
#
set -euo pipefail

export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_DIR="${ROOT_DIR}/Vendor"
SRC_DIR="${VENDOR_DIR}/src"
BUILD_DIR="${VENDOR_DIR}/build"
BIN_DIR="${VENDOR_DIR}/bin"
OPENSSL_OUT_DIR="${VENDOR_DIR}/openssl"
IDEVICE_OUT_DIR="${VENDOR_DIR}/idevice"

OPENSSL_VERSION="${OPENSSL_VERSION:-3.4.0}"
OPENSSL_URL="${OPENSSL_URL:-https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz}"
ZSIGN_REPO="${ZSIGN_REPO:-https://github.com/zhlynn/zsign.git}"
ZSIGN_REF="${ZSIGN_REF:-master}"
IDEVICE_REPO="${IDEVICE_REPO:-https://github.com/jkcoxson/idevice.git}"
IDEVICE_REF="${IDEVICE_REF:-master}"
ALTSIGN_REPO="${ALTSIGN_REPO:-https://github.com/rileytestut/AltSign.git}"
ALTSIGN_REF="${ALTSIGN_REF:-main}"

MODE="all"
ARCH_MODE="universal"
FETCH_ALTSIGN=0
OFFLINE="${AIRSIGN_OFFLINE:-0}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --check           Verify required toolchains and print missing prerequisites
  --zsign-only      Build only static OpenSSL (if needed) + zsign into Vendor/bin/zsign
  --idevice-only    Build only idevice FFI into Vendor/idevice/
  --with-altsign    Also clone AltSign into Vendor/src/AltSign for reference/SPM integration
  --host-only       Build for the host architecture only ($(uname -m))
  --universal       Build universal arm64 + x86_64 binaries/libraries (default)
  --offline         Skip git fetch/pull when sources already exist in Vendor/src/
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) MODE="check"; shift ;;
    --zsign-only) MODE="zsign"; shift ;;
    --idevice-only) MODE="idevice"; shift ;;
    --with-altsign) FETCH_ALTSIGN=1; shift ;;
    --host-only) ARCH_MODE="host"; shift ;;
    --universal) ARCH_MODE="universal"; shift ;;
    --offline) OFFLINE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

log() { printf "[AirSign deps] %s\n" "$*" >&2; }
warn() { printf "[AirSign deps] WARNING: %s\n" "$*" >&2; }
fail() { printf "[AirSign deps] ERROR: %s\n" "$*" >&2; exit 1; }

target_arches() {
  if [[ "${ARCH_MODE}" == "universal" ]]; then
    echo "arm64 x86_64"
  else
    uname -m
  fi
}

find_existing_openssl() {
  if [[ -n "${OPENSSL_ROOT_DIR:-}" && -d "${OPENSSL_ROOT_DIR}" ]]; then
    echo "${OPENSSL_ROOT_DIR}"
    return 0
  fi
  if [[ -f "${OPENSSL_OUT_DIR}/lib/libcrypto.a" && -f "${OPENSSL_OUT_DIR}/include/openssl/evp.h" ]]; then
    echo "${OPENSSL_OUT_DIR}"
    return 0
  fi
  return 1
}

check_tools() {
  local missing=0
  local need_rust=0
  local need_cpp=0

  if [[ "${MODE}" == "all" || "${MODE}" == "check" || "${MODE}" == "zsign" ]]; then
    need_cpp=1
  fi
  if [[ "${MODE}" == "all" || "${MODE}" == "check" || "${MODE}" == "idevice" ]]; then
    need_rust=1
  fi

  for cmd in git lipo xcrun curl tar; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
      warn "Missing required tool: ${cmd}"
      missing=1
    fi
  done

  if [[ "${need_cpp}" -eq 1 ]]; then
    for cmd in clang++ clang make perl; do
      if ! command -v "${cmd}" >/dev/null 2>&1; then
        warn "Missing C/C++ build tool: ${cmd}"
        missing=1
      fi
    done
  fi

  if [[ "${need_rust}" -eq 1 ]]; then
    for cmd in cargo rustc rustup; do
      if ! command -v "${cmd}" >/dev/null 2>&1; then
        warn "Missing Rust toolchain command: ${cmd}"
        missing=1
      fi
    done
    if command -v rustup >/dev/null 2>&1 && [[ "${ARCH_MODE}" == "universal" ]]; then
      local installed_targets
      installed_targets="$(rustup target list --installed || true)"
      for target in aarch64-apple-darwin x86_64-apple-darwin; do
        if ! grep -qx "${target}" <<<"${installed_targets}"; then
          warn "Missing Rust target '${target}' (run: rustup target add ${target})"
          missing=1
        fi
      done
    fi
  fi

  if [[ "${missing}" -ne 0 ]]; then
    cat >&2 <<'EOF'

Install missing prerequisites on macOS:
  1. Xcode Command Line Tools:
     xcode-select --install
  2. Rust toolchain + universal targets:
     curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
     rustup target add aarch64-apple-darwin x86_64-apple-darwin
EOF
    return 1
  fi

  log "All required toolchains found."
  return 0
}

sync_repo() {
  local name="$1"
  local url="$2"
  local ref="$3"
  local dest="${SRC_DIR}/${name}"

  mkdir -p "${SRC_DIR}"
  if [[ -d "${dest}/.git" ]]; then
    if [[ "${OFFLINE}" -eq 1 ]]; then
      log "Using cached ${name} at ${dest} (offline mode)."
      return 0
    fi
    log "Updating ${name} (${ref})..."
    git -C "${dest}" fetch --tags --prune origin
    git -C "${dest}" checkout "${ref}"
    git -C "${dest}" pull --ff-only origin "${ref}" || true
  else
    [[ "${OFFLINE}" -eq 0 ]] || fail "${name} missing in ${dest} while --offline is set."
    log "Cloning ${name} from ${url}..."
    git clone --depth 1 --branch "${ref}" "${url}" "${dest}"
  fi
}

build_static_openssl() {
  local tarball="${SRC_DIR}/openssl-${OPENSSL_VERSION}.tar.gz"
  local ossl_src="${SRC_DIR}/openssl-${OPENSSL_VERSION}"

  mkdir -p "${SRC_DIR}" "${OPENSSL_OUT_DIR}/lib" "${OPENSSL_OUT_DIR}/include"
  if [[ ! -f "${tarball}" ]]; then
    log "Downloading OpenSSL ${OPENSSL_VERSION}..."
    curl -fsSL "${OPENSSL_URL}" -o "${tarball}"
  fi

  local arches_str
  arches_str="$(target_arches)"
  local crypto_libs=()
  local ssl_libs=()
  local first_include=""

  for arch in ${arches_str}; do
    local bdir="${BUILD_DIR}/openssl/${arch}"
    local idir="${BUILD_DIR}/openssl/install-${arch}"
    rm -rf "${bdir}" "${idir}"
    mkdir -p "${bdir}" "${idir}"

    tar -xzf "${tarball}" -C "${bdir}" --strip-components=1

    local ossl_target
    case "${arch}" in
      arm64) ossl_target="darwin64-arm64-cc" ;;
      x86_64) ossl_target="darwin64-x86_64-cc" ;;
      *) fail "Unsupported OpenSSL arch: ${arch}" ;;
    esac

    log "Building static OpenSSL ${OPENSSL_VERSION} (${arch})..."
    (
      cd "${bdir}"
      ./Configure "${ossl_target}" no-shared no-module no-tests no-apps no-docs \
        --prefix="${idir}" \
        -mmacosx-version-min=15.0 >/dev/null
      make -j"$(sysctl -n hw.ncpu)" build_libs >/dev/null
      make install_dev >/dev/null
    )

    local lib_dir="${idir}/lib"
    if [[ ! -f "${lib_dir}/libcrypto.a" && -f "${idir}/lib64/libcrypto.a" ]]; then
      lib_dir="${idir}/lib64"
    fi
    crypto_libs+=("${lib_dir}/libcrypto.a")
    ssl_libs+=("${lib_dir}/libssl.a")
    if [[ -z "${first_include}" ]]; then
      first_include="${idir}/include"
    fi
  done

  rm -rf "${OPENSSL_OUT_DIR}/include"
  cp -R "${first_include}" "${OPENSSL_OUT_DIR}/include"

  if [[ "${#crypto_libs[@]}" -gt 1 ]]; then
    lipo -create "${crypto_libs[@]}" -output "${OPENSSL_OUT_DIR}/lib/libcrypto.a"
    lipo -create "${ssl_libs[@]}" -output "${OPENSSL_OUT_DIR}/lib/libssl.a"
  else
    cp "${crypto_libs[0]}" "${OPENSSL_OUT_DIR}/lib/libcrypto.a"
    cp "${ssl_libs[0]}" "${OPENSSL_OUT_DIR}/lib/libssl.a"
  fi

  log "Static OpenSSL ready at ${OPENSSL_OUT_DIR} ($(lipo -archs "${OPENSSL_OUT_DIR}/lib/libcrypto.a"))"
}

ensure_openssl() {
  local existing
  if existing="$(find_existing_openssl)"; then
    local libcrypto="${existing}/lib/libcrypto.a"
    if [[ ! -f "${libcrypto}" && -f "${existing}/lib/libcrypto.dylib" ]]; then
      libcrypto="${existing}/lib/libcrypto.dylib"
    fi
    if [[ "${ARCH_MODE}" == "host" ]] || (lipo -info "${libcrypto}" 2>/dev/null | grep -q "arm64" && lipo -info "${libcrypto}" 2>/dev/null | grep -q "x86_64"); then
      echo "${existing}"
      return 0
    fi
  fi
  build_static_openssl >/dev/null
  echo "${OPENSSL_OUT_DIR}"
}

build_zsign() {
  local openssl_prefix
  openssl_prefix="$(ensure_openssl)"

  sync_repo "zsign" "${ZSIGN_REPO}" "${ZSIGN_REF}"
  local src="${SRC_DIR}/zsign"
  mkdir -p "${BIN_DIR}" "${BUILD_DIR}/zsign"

  local cxx_root="${src}/src"
  [[ -d "${cxx_root}" ]] || cxx_root="${src}"

  local cxx_files=()
  while IFS= read -r f; do
    cxx_files+=("$f")
  done < <(find "${cxx_root}" -maxdepth 2 -name '*.cpp' | sort)
  [[ "${#cxx_files[@]}" -gt 0 ]] || fail "No C++ source files found in ${cxx_root}"

  local c_files=()
  while IFS= read -r f; do
    c_files+=("$f")
  done < <(find "${cxx_root}/third-party/zlib" -maxdepth 1 -name '*.c' | sort)
  for mz in ioapi.c zip.c unzip.c; do
    if [[ -f "${cxx_root}/third-party/minizip/${mz}" ]]; then
      c_files+=("${cxx_root}/third-party/minizip/${mz}")
    fi
  done

  local zsign_version
  zsign_version="$(git -C "${src}" describe --tags --always 2>/dev/null | sed 's/^v//' || true)"
  [[ -n "${zsign_version}" ]] || zsign_version="0.0.0-dev"

  local libcrypto_arg="${openssl_prefix}/lib/libcrypto.a"
  if [[ ! -f "${libcrypto_arg}" ]]; then
    libcrypto_arg="${openssl_prefix}/lib/libcrypto.dylib"
  fi

  local arches_str
  arches_str="$(target_arches)"
  local built_bins=()

  for arch in ${arches_str}; do
    local bdir="${BUILD_DIR}/zsign/${arch}"
    rm -rf "${bdir}"
    mkdir -p "${bdir}/objs"
    log "Compiling zsign (${arch})..."

    local objs=()
    local idx=0
    for cf in "${c_files[@]}"; do
      idx=$((idx + 1))
      local obj="${bdir}/objs/c_${idx}.o"
      clang -O3 -arch "${arch}" -mmacosx-version-min=14.0 \
        -I"${cxx_root}/third-party/zlib" \
        -I"${cxx_root}/third-party/minizip" \
        -c "${cf}" -o "${obj}"
      objs+=("${obj}")
    done

    for cppf in "${cxx_files[@]}"; do
      idx=$((idx + 1))
      local obj="${bdir}/objs/cpp_${idx}.o"
      clang++ -std=c++11 -O3 -arch "${arch}" -mmacosx-version-min=14.0 \
        -DZSIGN_VERSION="${zsign_version}" \
        -I"${cxx_root}" -I"${cxx_root}/common" \
        -I"${cxx_root}/third-party/zlib" \
        -I"${openssl_prefix}/include" \
        -c "${cppf}" -o "${obj}"
      objs+=("${obj}")
    done

    clang++ -arch "${arch}" -mmacosx-version-min=14.0 \
      "${objs[@]}" "${libcrypto_arg}" \
      -o "${bdir}/zsign"
    built_bins+=("${bdir}/zsign")
  done

  if [[ "${#built_bins[@]}" -gt 1 ]]; then
    lipo -create "${built_bins[@]}" -output "${BIN_DIR}/zsign"
  else
    cp "${built_bins[0]}" "${BIN_DIR}/zsign"
  fi
  chmod +x "${BIN_DIR}/zsign"
  log "zsign ready at ${BIN_DIR}/zsign ($(lipo -archs "${BIN_DIR}/zsign"))"
}

build_idevice() {
  sync_repo "idevice" "${IDEVICE_REPO}" "${IDEVICE_REF}"
  local src="${SRC_DIR}/idevice"
  mkdir -p "${IDEVICE_OUT_DIR}/lib" "${IDEVICE_OUT_DIR}/include"

  local ffi_pkg="${IDEVICE_FFI_PACKAGE:-idevice-ffi}"
  local features_arg=()
  if [[ -n "${IDEVICE_FFI_FEATURES:-}" ]]; then
    features_arg=(--no-default-features --features "${IDEVICE_FFI_FEATURES}")
  fi

  local offline_arg=()
  if [[ "${OFFLINE}" -eq 1 ]]; then
    offline_arg=(--offline)
  fi

  local rust_targets=()
  if [[ "${ARCH_MODE}" == "universal" ]]; then
    rust_targets=(aarch64-apple-darwin x86_64-apple-darwin)
  else
    case "$(uname -m)" in
      arm64) rust_targets=(aarch64-apple-darwin) ;;
      x86_64) rust_targets=(x86_64-apple-darwin) ;;
      *) fail "Unsupported host architecture: $(uname -m)" ;;
    esac
  fi

  local libs=()
  for target in "${rust_targets[@]}"; do
    log "Building ${ffi_pkg} (${target})..."
    cargo build \
      --manifest-path "${src}/Cargo.toml" \
      -p "${ffi_pkg}" \
      --release \
      --target "${target}" \
      ${offline_arg[@]+"${offline_arg[@]}"} \
      ${features_arg[@]+"${features_arg[@]}"}

    local lib_path
    lib_path="$(find "${src}/target/${target}/release" -maxdepth 1 -name 'libidevice*.a' | head -n 1 || true)"
    [[ -n "${lib_path}" && -f "${lib_path}" ]] || fail "Expected static library libidevice*.a missing under ${src}/target/${target}/release"
    libs+=("${lib_path}")
  done

  if [[ "${#libs[@]}" -gt 1 ]]; then
    lipo -create "${libs[@]}" -output "${IDEVICE_OUT_DIR}/lib/libidevice_ffi.a"
  else
    cp "${libs[0]}" "${IDEVICE_OUT_DIR}/lib/libidevice_ffi.a"
  fi

  local header_path
  header_path="$(find "${src}" -maxdepth 4 -name 'idevice.h' | head -n 1 || true)"
  if [[ -n "${header_path}" ]]; then
    cp "${header_path}" "${IDEVICE_OUT_DIR}/include/idevice.h"
    cat > "${IDEVICE_OUT_DIR}/include/module.modulemap" <<'EOF'
module CIdevice {
    header "idevice.h"
    link "idevice_ffi"
    export *
}
EOF
  else
    warn "idevice.h not found automatically in ${src}; check cbindgen output."
  fi

  log "idevice-ffi ready at ${IDEVICE_OUT_DIR}/lib/libidevice_ffi.a ($(lipo -archs "${IDEVICE_OUT_DIR}/lib/libidevice_ffi.a"))"
}

if [[ "${MODE}" == "check" ]]; then
  check_tools
  exit 0
fi

check_tools

if [[ "${MODE}" == "all" || "${MODE}" == "zsign" ]]; then
  build_zsign
fi

if [[ "${MODE}" == "all" || "${MODE}" == "idevice" ]]; then
  build_idevice
fi

if [[ "${FETCH_ALTSIGN}" -eq 1 ]]; then
  sync_repo "AltSign" "${ALTSIGN_REPO}" "${ALTSIGN_REF}"
fi

log "Phase 1 dependency build complete."
