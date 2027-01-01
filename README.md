# gen7-zeditor

[Zed](https://zed.dev) from nixpkgs with a few patches that make it usable on
slow GPUs, and a [Jujutsu](https://jj-vcs.dev) panel in place of the Git one. It is developed on an Intel HD Graphics 4000 (Ivy Bridge, Gen7)
laptop, where stock Zed scrolls at ~13 fps on a 1080p screen; with these patches
it reaches ~60 fps.

The flake builds nixpkgs' `zed-editor` with the patches in [`patches/`](patches).
0001–0003 apply to the GPUI crates (Zed's UI framework, vendored from
[zed-industries/gpui](https://github.com/zed-industries/gpui)), 0004 to Zed. CI builds every change and pushes it to the
[`zeditor`](https://zeditor.cachix.org) Cachix cache, so consumers download the
result instead of compiling Zed.

The investigation, the patches and this repository were written by Claude, an AI
model by Anthropic; see [How this was made](#how-this-was-made).

## Why stock Zed is slow on old GPUs

Zed's renderer (GPUI on wgpu) redraws the whole window every frame. Profiling
a Zed release before 1.30 with apitrace on the HD 4000 at 1920×1060 showed
~52 ms of GPU time per frame:

| Work per frame                | GPU time | Cause                                                                  |
| ----------------------------- | -------- | ---------------------------------------------------------------------- |
| Window drop shadow            | ~16 ms   | blur shader evaluated for every pixel of the window, interior included |
| Overlapping background quads  | ~15 ms   | every pixel loads its quad record from a storage buffer                |
| Bordered and rounded quads    | ~14 ms   | same, plus the SDF math                                                |
| Quads outside their clip rect | ~6 ms    | rasterized in full, discarded in the fragment shader                   |
| Text                          | 0.06 ms  |                                                                        |

That is ~12 fragment shader invocations per pixel. A modern GPU does this in a
millisecond; the HD 4000's 16 EUs need 50. The cost scales with window area,
which is why a small Zed window felt fine while a full screen one did not.

Once the GPU side was fixed, a second limit showed up: GPUI does not start a
frame until the compositor's frame callback for the previous one arrives, so
CPU (~14 ms), GPU (~7 ms) and composition run one after another and most frames
miss the 16.7 ms refresh interval.

## Patches

- **`0001-gpui_wgpu-skip-redundant-fragment-work`** (shaders only):
  - the vertex shader passes the "plain solid background" interior of a bordered
    or rounded quad as a flat varying, and those pixels return without loading
    the quad record or evaluating the SDF;
  - pixels deep inside a drop shadow, where its coverage is exactly 1, return
    without evaluating the blur.

  The patch used to do more. Zed 1.30 clips quads and shadows to the content
  mask itself, draws opaque rectangles front to back with a depth test and
  replaced the shadow's blur loop with a closed formula, so those parts were
  dropped.

  Output is pixel-identical on llvmpipe; on the HD 4000 a few shadow interiors
  differ by 1/255, from the GPU's own rounding.

- **`0002-gpui_linux-start-frames-before-the-compositor-callback`** (Wayland):
  when a redraw is requested while the last frame's callback is still pending,
  the next frame starts right away, at most one frame ahead. On OpenGL, which
  only has FIFO presentation, the next swap waits for the previous frame to be
  shown, so frames stay paced to the display. On Vulkan, Zed asks for Mailbox
  (upstream's choice), which never waits: while you scroll or type, up to two
  frames per refresh are drawn and the compositor shows the newest. It only
  kicks in while the compositor delivers callbacks at display rate, so windows
  on hidden workspaces, which still get the occasional callback, never block in
  a swap. Set `GEN7_ZEDITOR_EAGER_FRAMES=0` to turn it off.

- **`0003-gpui_wgpu-read-wgpu-instance-flags-from-the-environment`**: Zed
  creates its wgpu instance with fixed flags, so wgpu's environment variables
  are ignored and Vulkan drivers that report no conformance version (hasvk on
  Ivy Bridge) stay hidden; Zed then runs on OpenGL. With this patch
  `WGPU_ALLOW_UNDERLYING_NONCOMPLIANT_ADAPTER=1` exposes such a driver and Zed
  prefers it. Without the variable nothing changes.

- **`0004-git_ui-add-a-jujutsu-panel`**: see [Jujutsu panel](#jujutsu-panel).

### Measurements

HD 4000, niri, tiled full-width window on a 1920×1080 monitor, 2923-line Rust
file, OpenGL backend:

| Scenario                                            | Stock Zed 1.25.3 | Patched |
| --------------------------------------------------- | ---------------- | ------- |
| Holding an arrow key (35 repeats/s), frames drawn/s | 13.3             | 58.7    |
| Wheel scrolling, frames drawn/s                     | 13.3             | 48.2    |
| Wheel scrolling, laptop panel (1366×768)            | –                | 59.1    |

With the shaders of Zed 1.30.2, drawn offscreen at 1920×1060 on the HD 4000
(hasvk; OpenGL is within 3 ms), time per frame including ~3.3 ms of overhead:

| Scene                                     | Stock 1.30.2 | Patch 0001 |
| ----------------------------------------- | ------------ | ---------- |
| Zed-like window (shadow, panels, editor)  | 17 ms        | 8 ms       |
| 3 full-window bordered, rounded quads     | 47 ms        | 9 ms       |
| 3 full-window drop shadows                | 30 ms        | 10 ms      |

## Using it

### NixOS / home-manager

```nix
{
  inputs.gen7-zeditor.url = "github:elwrcl/gen7-zeditor";
  # Do not add `inputs.nixpkgs.follows` here: the cache only has builds for the
  # nixpkgs revision locked in this repo.
}
```

Trust the cache on the host, otherwise Zed is built locally (that takes hours on
the hardware this is meant for):

```nix
nix.settings = {
  substituters = [ "https://zeditor.cachix.org" ];
  trusted-public-keys = [
    "zeditor.cachix.org-1:xYqrNAPukHTxXEJokxHyBK2XVq+raS75I8L2aYcIC4Y="
  ];
};
```

Then use the package, for example with home-manager:

```nix
programs.zed-editor = {
  enable = true;
  package = inputs.gen7-zeditor.packages.x86_64-linux.zed-editor;
};
```

`overlays.default` applies the same patches to your own nixpkgs' `zed-editor`,
but that build will not be in the cache unless the revisions match. It needs Zed
1.33 or a nearby release: older ones still have GPUI in Zed's own source tree.

### Try it without installing

```sh
nix run github:elwrcl/gen7-zeditor
```

## Settings that help on slow GPUs

- On a tiling compositor that does not tell windows they are tiled (niri without
  `prefer-no-csd`, for example), Zed draws its own window shadow on every frame.
  `"window_decorations": "server"` in Zed's settings avoids that.
- On Ivy Bridge, `WGPU_ALLOW_UNDERLYING_NONCOMPLIANT_ADAPTER=1` (patch 0003)
  switches Zed to hasvk. Throughput is the same as OpenGL when both are paced
  to the display; Mailbox mainly helps heavy scenes such as scrolling with
  many search highlights (44 → 55 frames/s in the benchmark), at the cost of
  extra GPU work while scrolling. Check which backend is used with
  `grep 'Selected GPU adapter' ~/.local/share/zed/logs/Zed.log`.

## Jujutsu panel

`ctrl-shift-g` opens it. It runs the `jj` on your `PATH` and needs a local
project.

- At the top, the closest bookmark and how many changes the working copy is ahead
  of it. The arrow next to it moves the bookmark up to the latest described change,
  so publishing is Commit, arrow, Push.
- **Changes** tab: the files changed in the working copy and its parents, optionally grouped by
  folder. Clicking one shows its diff; the working copy's side can be edited.
  Ctrl- or shift-click marks several files to squash, move or discard together.
- Arrows, and dragging, move files between the working copy and its parent, unless
  the parent is immutable.
- Squash, Split and Discard buttons on every hunk of a diff. With lines selected
  they apply to just those lines. They are also available as
  `jj_panel::SquashSelection`, `SplitSelection` and `DiscardSelection`.
- Conflicted files. They open at the first conflict, rewritten with Git's conflict
  markers where possible, so Zed's buttons for choosing a side work. Right-click
  to take one side for the whole file.
- A description editor at the bottom: `alt-enter` describes the working copy, `ctrl-enter`
  also starts a new change (`jj commit`).
- **Log** tab: the graph, filtered by a revset. Clicking a change lists its files;
  right-click for edit, new, describe, squash, rebase, merge, duplicate, revert,
  bookmark, push, abandon and the change's earlier versions. Dropping a change on
  another one offers to rebase or squash it, dropping files moves them there.
  Ctrl- or shift-click marks several changes to squash, rebase, merge, duplicate
  or abandon together.
- Bookmarks: click one to start a change on it, drag it to another change in the
  log, or create, move, rename, delete, forget, push, track and untrack.
- Workspaces: create one next to the repository (`repo` and `tests` give
  `repo-tests`), open it in a new window, rename, forget or delete it. When another
  workspace rewrote this one's working copy, the panel offers to update the files.
- Undo, redo, absorb, fetch, push, and the operation log, which can restore an
  earlier operation.
- "View History" on a file shows the changes that touched it.

Keys while the list is focused:

| Key                 | Action                                             |
| ------------------- | -------------------------------------------------- |
| arrows, `enter`     | move, expand or collapse, open                     |
| `1`, `2`            | Changes tab, Log tab                               |
| `space`             | mark a file or change                                       |
| `o`                 | open the file itself                               |
| `s`                 | squash into the parent                             |
| `delete`            | discard a file, abandon a change, delete a bookmark |
| `e`, `n`, `d`, `b`  | edit, new on top, describe, bookmark               |
| `ctrl-z`, `ctrl-shift-z` | `jj undo`, `jj redo`                          |
| `alt-up`, `alt-down` | swap a change with the one above or below it       |
| `u`, `p`            | move the closest bookmark up, push                 |
| `menu`, `shift-f10` | context menu                                       |
| `tab`               | to the description editor and back                 |

Zed's Git UI is still there but off by default. To get it back:

```json
{
  "git_panel": { "button": true },
  "title_bar": { "show_branch_name": true, "show_worktree_name": true },
  "git": { "show_stage_restore_buttons": true }
}
```

The change markers in the editor's gutter and blame read the colocated Git
repository, whose `HEAD` is the working copy's parent. Without one the panel
offers to add it (`jj git colocation enable`). The blame gutter shows change IDs.

## Updates

A weekly workflow updates nixpkgs, builds Zed with the patches and only commits
the new lock when the build succeeds, so the lock never points at an uncached
build. A failed run usually means a new Zed release changed the patched code and
the patches need rebasing.

## Working on the patches

`nix build` recompiles all of Zed for every change. For iterating there is an
incremental setup that uses the dev shell (same toolchain, libraries and
vendored crates as the package):

```sh
scripts/dev-setup.sh ../zed-work   # once: patched Zed and GPUI checkouts, vendored crates
scripts/dev-build.sh ../zed-work   # after each change
../zed-work/out/bin/zeditor
```

The first build takes as long as a full build; after that, a change to
`gpui_linux` or `gpui_wgpu` rebuilds in about six minutes on an i5-3210M
(`release-fast` profile: no LTO, 16 codegen units). Edit `../zed-work/gpui`
or `../zed-work/zed`, then regenerate the patches with
`scripts/update-patches.sh ../zed-work`.

## How this was made

This repository is the result of a debugging session in
[Claude Code](https://claude.com/claude-code) with Claude Opus 5.5:

- **Claude** profiled stock Zed on the HD 4000 (Gallium HUD counters, apitrace
  GPU timing per draw call, Mesa shader statistics, perf), found the causes
  described above, wrote both patches, verified them with pixel-diffed
  screenshots and repeatable benchmarks, and wrote the flake, scripts, CI
  workflows and this README.

Review the patches as you would any third-party change before relying on them.

## License

GPL-3.0-or-later, like Zed itself. The patches modify Zed's source; Zed's own
licenses apply to everything they touch.
