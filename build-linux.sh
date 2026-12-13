#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GPUI_DIR="${ROOT_DIR}/gpui"
CRATE_MANIFEST="${GPUI_DIR}/crates/phonon-gpui/Cargo.toml"
WORKSPACE_MANIFEST="${GPUI_DIR}/Cargo.toml"
PACKAGING_DIR="${GPUI_DIR}/packaging"
DIST_DIR="${GPUI_DIR}/dist"

MODE="package"
if [[ $# -gt 0 ]]; then
    case "$1" in
        --check)
            MODE="check"
            ;;
        --release-bin)
            MODE="release-bin"
            ;;
        --package|build)
            MODE="package"
            ;;
        -h|--help)
            cat <<'EOF'
Usage: ./build-linux.sh [--check | --release-bin | --package]

Modes:
  (default)       Build single self-contained release binary, stage PhononReader.AppDir,
                  create phonon-reader-linux-<arch>.tar.gz, and build .AppImage if appimagetool is available.
  --check         Run cargo check & cargo test verification cleanly on any host (Linux or macOS).
  --release-bin   Build release binary and print its absolute path on stdout.
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1 (try --help)" >&2
            exit 2
            ;;
    esac
fi

resolve_manifest_args() {
    if [[ -f "${WORKSPACE_MANIFEST}" ]]; then
        MANIFEST_ARGS=(--manifest-path "${WORKSPACE_MANIFEST}" -p phonon-gpui)
        DEFAULT_TARGET_DIR="${GPUI_DIR}/target"
    else
        MANIFEST_ARGS=(--manifest-path "${CRATE_MANIFEST}")
        DEFAULT_TARGET_DIR="/tmp/phonon-cargo-gpui"
    fi
}

check_linux_system_deps() {
    if [[ "$(uname -s)" != "Linux" ]]; then
        return 0
    fi

    if ! command -v pkg-config >/dev/null 2>&1; then
        echo "Error: pkg-config is required on Linux to locate Wayland, X11/xkbcommon, Vulkan, and ALSA headers." >&2
        print_linux_install_hints
        exit 1
    fi

    local missing=()
    local required_pc=(
        "wayland-client:libwayland-dev"
        "xkbcommon:libxkbcommon-dev"
        "xkbcommon-x11:libxkbcommon-x11-dev"
        "xcb:libxcb1-dev"
        "alsa:libasound2-dev"
    )

    for entry in "${required_pc[@]}"; do
        local pc_name="${entry%%:*}"
        local deb_pkg="${entry##*:}"
        if ! pkg-config --exists "${pc_name}" 2>/dev/null; then
            missing+=("${pc_name} (${deb_pkg})")
        fi
    done

    if [[ ! -f /usr/include/vulkan/vulkan.h && ! -f /usr/local/include/vulkan/vulkan.h ]] \
        && ! pkg-config --exists vulkan 2>/dev/null; then
        missing+=("vulkan (libvulkan-dev)")
    fi

    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "Missing required Linux system development headers for GPUI Wayland/X11/Vulkan/ALSA:" >&2
        for item in "${missing[@]}"; do
            echo "  - ${item}" >&2
        done
        echo "" >&2
        print_linux_install_hints
        exit 1
    fi
}

print_linux_install_hints() {
    cat >&2 <<'EOF'
Install required system packages for your distribution:

  Ubuntu / Debian:
    sudo apt-get update && sudo apt-get install -y \
      build-essential pkg-config cmake clang \
      libwayland-dev libxkbcommon-dev libxkbcommon-x11-dev \
      libxcb1-dev libxcb-render0-dev libxcb-shape0-dev libxcb-xfixes0-dev \
      libvulkan-dev libasound2-dev libssl-dev

  Fedora / RHEL:
    sudo dnf install -y \
      gcc gcc-c++ pkgconf-pkg-config cmake clang \
      wayland-devel libxkbcommon-devel libxkbcommon-x11-devel \
      libxcb-devel vulkan-loader-devel alsa-lib-devel openssl-devel

  Arch Linux:
    sudo pacman -S --needed \
      base-devel pkgconf cmake clang \
      wayland libxkbcommon libxkbcommon-x11 libxcb vulkan-headers vulkan-icd-loader alsa-lib openssl
EOF
}

normalize_arch() {
    local raw_arch
    raw_arch="$(uname -m)"
    case "${raw_arch}" in
        x86_64|amd64) echo "x86_64" ;;
        aarch64|arm64) echo "aarch64" ;;
        *) echo "${raw_arch}" ;;
    esac
}

resolve_manifest_args
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-${DEFAULT_TARGET_DIR}}"

if [[ "${MODE}" == "check" ]]; then
    check_linux_system_deps
    echo "==> Checking phonon-gpui (CARGO_TARGET_DIR=${CARGO_TARGET_DIR})"
    cargo check "${MANIFEST_ARGS[@]}" --all-targets
    echo "==> Running phonon-gpui unit & integration test suite"
    cargo test "${MANIFEST_ARGS[@]}"
    echo "==> Verification passed!"
    exit 0
fi

if [[ "${MODE}" == "release-bin" ]]; then
    check_linux_system_deps
    cargo build "${MANIFEST_ARGS[@]}" --release --bin phonon-reader >&2
    BIN_PATH="${CARGO_TARGET_DIR}/release/phonon-reader"
    if [[ ! -x "${BIN_PATH}" ]]; then
        echo "Error: expected binary not found at ${BIN_PATH}" >&2
        exit 1
    fi
    printf '%s\n' "${BIN_PATH}"
    exit 0
fi

# Full release build + AppDir + tar.gz + optional AppImage packaging
check_linux_system_deps
ARCH="$(normalize_arch)"

echo "==> Building self-contained release binary phonon-reader (${ARCH})…"
cargo build "${MANIFEST_ARGS[@]}" --release --bin phonon-reader

BIN_PATH="${CARGO_TARGET_DIR}/release/phonon-reader"
if [[ ! -x "${BIN_PATH}" ]]; then
    echo "Error: expected release binary at ${BIN_PATH}" >&2
    exit 1
fi

APPDIR="${DIST_DIR}/PhononReader.AppDir"
rm -rf "${APPDIR}"
mkdir -p \
    "${APPDIR}/usr/bin" \
    "${APPDIR}/usr/share/applications" \
    "${APPDIR}/usr/share/icons/hicolor/scalable/apps" \
    "${APPDIR}/usr/share/phonon-reader"

cp "${BIN_PATH}" "${APPDIR}/usr/bin/phonon-reader"
chmod +x "${APPDIR}/usr/bin/phonon-reader"

cp "${PACKAGING_DIR}/AppRun" "${APPDIR}/AppRun"
chmod +x "${APPDIR}/AppRun"

cp "${PACKAGING_DIR}/phonon-reader.desktop" "${APPDIR}/phonon-reader.desktop"
cp "${PACKAGING_DIR}/phonon-reader.desktop" "${APPDIR}/usr/share/applications/phonon-reader.desktop"

cp "${PACKAGING_DIR}/phonon-reader.svg" "${APPDIR}/phonon-reader.svg"
cp "${PACKAGING_DIR}/phonon-reader.svg" "${APPDIR}/usr/share/icons/hicolor/scalable/apps/phonon-reader.svg"
ln -sf "phonon-reader.svg" "${APPDIR}/.DirIcon"

if [[ -n "${PHONON_BUNDLE_AUDIOCPP_DIR:-}" && -d "${PHONON_BUNDLE_AUDIOCPP_DIR}" ]]; then
    echo "==> Bundling audio.cpp runtime from ${PHONON_BUNDLE_AUDIOCPP_DIR}"
    cp -a "${PHONON_BUNDLE_AUDIOCPP_DIR}" "${APPDIR}/usr/share/phonon-reader/audiocpp"
fi

if [[ -n "${PHONON_BUNDLE_MODELS_DIR:-}" && -d "${PHONON_BUNDLE_MODELS_DIR}" ]]; then
    echo "==> Bundling offline Phonon models from ${PHONON_BUNDLE_MODELS_DIR}"
    cp -a "${PHONON_BUNDLE_MODELS_DIR}" "${APPDIR}/usr/share/phonon-reader/models"
fi

TARBALL="${DIST_DIR}/phonon-reader-linux-${ARCH}.tar.gz"
mkdir -p "${DIST_DIR}"
tar -C "${DIST_DIR}" -czf "${TARBALL}" "PhononReader.AppDir"
echo "==> Staged AppDir:   ${APPDIR}"
echo "==> Portable archive: ${TARBALL}"

if command -v appimagetool >/dev/null 2>&1 && [[ "$(uname -s)" == "Linux" ]]; then
    APPIMAGE_OUT="${DIST_DIR}/PhononReader-${ARCH}.AppImage"
    echo "==> Building AppImage with appimagetool…"
    ARCH="${ARCH}" appimagetool "${APPDIR}" "${APPIMAGE_OUT}"
    chmod +x "${APPIMAGE_OUT}"
    echo "==> AppImage ready:   ${APPIMAGE_OUT}"
else
    echo "==> Note: Install 'appimagetool' on Linux to also emit PhononReader-${ARCH}.AppImage."
fi
