#!/usr/bin/env bash
# One-time setup of a work directory for incremental Zed builds:
#
#   <workdir>/zed/     Zed at the tag the locked nixpkgs builds, 0004 applied
#   <workdir>/gpui/    GPUI at the revision that Zed pins, 0001-0003 applied
#                      (both as working-copy changes)
#   <workdir>/vendor/  nixpkgs' vendored crates, with nixpkgs' webrtc-sys fix
#   <workdir>/.cargo/  cargo config pointing crates.io and git deps at vendor/,
#                      and the GPUI crates at gpui/ (cargo also reads config
#                      from parent directories)
#
#   scripts/dev-setup.sh <workdir>
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)

if [ -z "${GEN7_ZED_VENDOR:-}" ]; then
  exec nix develop "$repo" -c "$0" "$@"
fi

work=$(mkdir -p "$1" && cd "$1" && pwd)

if [ ! -d "$work/zed" ]; then
  git clone --depth 1 --branch "v$GEN7_ZED_VERSION" https://github.com/zed-industries/zed "$work/zed"
  git -C "$work/zed" apply "$repo"/patches/0004-*.patch
fi

gpui_url=https://github.com/zed-industries/gpui
if [ ! -d "$work/gpui" ]; then
  gpui_rev=$(grep -m1 -oP "git\+$gpui_url\?[^\"]*#\K[0-9a-f]+" "$work/zed/Cargo.lock")
  git init -q "$work/gpui.tmp"
  git -C "$work/gpui.tmp" fetch --depth 1 "$gpui_url" "$gpui_rev"
  git -C "$work/gpui.tmp" checkout -q --detach FETCH_HEAD
  for patch in "$repo"/patches/000[1-3]-*.patch; do
    git -C "$work/gpui.tmp" apply "$patch"
  done
  mv "$work/gpui.tmp" "$work/gpui"
fi

if [ ! -d "$work/vendor" ]; then
  cp -r --no-preserve=mode "$GEN7_ZED_VENDOR" "$work/vendor.tmp"
  # Same substitutions as nixpkgs' postPatch: link the shared libwebrtc from
  # LK_CUSTOM_WEBRTC, and take glib headers from the store instead of a sysroot.
  for build_rs in "$work"/vendor.tmp/*/webrtc-sys-*/build.rs; do
    sed -i \
      -e 's|cargo:rustc-link-lib=static=webrtc|cargo:rustc-link-lib=dylib=webrtc|' \
      -e "s|builder.include(&glib_path);|builder.include(\"$GEN7_ZED_GLIB_INCLUDE\");|" \
      -e "s|builder.include(&glib_path_config);|builder.include(\"$GEN7_ZED_GLIB_CONFIG_INCLUDE\");|" \
      "$build_rs"
    grep -q 'dylib=webrtc' "$build_rs"
  done
  mv "$work/vendor.tmp" "$work/vendor"
fi

mkdir -p "$work/.cargo"
sed "s|@vendor@|$work/vendor|g" "$work/vendor/.cargo/config.toml" >"$work/.cargo/config.toml"
# Build GPUI from the checkout: cargo treats vendored crates as immutable and
# would not notice edits there.
{
  printf '\n[patch."%s"]\n' "$gpui_url"
  grep -B2 "^source = \"git+$gpui_url?" "$work/zed/Cargo.lock" | sed -n 's/^name = "\(.*\)"/\1/p' |
    while read -r crate; do
      manifest=$(grep -rlx --include=Cargo.toml "name = \"$crate\"" "$work/gpui/crates")
      printf '%s = { path = "%s" }\n' "$crate" "$(dirname "$manifest")"
    done
} >>"$work/.cargo/config.toml"

echo "ready; build with: $repo/scripts/dev-build.sh $work"
