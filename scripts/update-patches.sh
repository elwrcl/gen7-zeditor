#!/usr/bin/env bash
# Regenerate patches/ from the working-copy changes in a work directory made by
# scripts/dev-setup.sh (its zed/ and gpui/ checkouts).
#
#   scripts/update-patches.sh <workdir>
#
# Each patch covers a fixed set of files; anything else changed in the checkouts
# is left out. That includes Zed's Cargo.lock, which cargo rewrites to point at
# gpui/ and which has to match nixpkgs' vendored crates.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(cd "${1:?usage: $0 <workdir>}" && pwd)

# <checkout>: <files>
declare -A patch_files=(
  [0001-gpui_wgpu-skip-redundant-fragment-work]="gpui: crates/gpui_wgpu/src/shaders.wgsl"
  [0002-gpui_linux-start-frames-before-the-compositor-callback]="gpui: crates/gpui_linux/src/linux/wayland/window.rs"
  [0003-gpui_wgpu-read-wgpu-instance-flags-from-the-environment]="gpui: crates/gpui_wgpu/src/wgpu_context.rs"
  [0004-git_ui-add-a-jujutsu-panel]="zed: assets crates/git_ui crates/zed"
)

for name in "${!patch_files[@]}"; do
  checkout=$work/${patch_files[$name]%%:*}
  files=${patch_files[$name]#*: }
  # shellcheck disable=SC2086 # file lists are space separated on purpose
  (
    cd "$checkout"
    git add --intent-to-add -- $files # so that new files show up in the diff
    git diff --no-color --no-ext-diff HEAD -- $files
  ) >"$here/patches/$name.patch"
  if [ ! -s "$here/patches/$name.patch" ]; then
    echo "no changes for $name in $checkout" >&2
    exit 1
  fi
  echo "patches/$name.patch"
done
