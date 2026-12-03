# go60-zmk-config

A custom ZMK keymap and firmware configuration for the MoErgo Go60 split keyboard.

## Overview

This is a programming-focused layout for a mixed keyboard-and-mouse workflow. It keeps familiar row-staggered conventions, avoids home-row modifiers, and makes most shortcuts and window-management actions available to the left hand while the right stays on the mouse. Layers provide comfortable symbols, navigation, a numpad, and locale-specific characters without sacrificing easy transitions to a laptop keyboard. Firmware-level remapping keeps the same physical shortcut muscle memory on Linux and macOS.

The thumb keys provide the main layer access:

- **Nav** puts arrows, Home/End, page movement, and common navigation shortcuts under the left hand, with a complete numpad on the right.
- **Symbol** arranges programming punctuation across both halves and adds locale-specific AltGr characters on the right.
- **Function** exposes F1–F24 in rows.
- **Gaming** replaces tap-hold and sticky behavior with plain modifiers and keys for predictable game input; games using WASD need to be rebound to ESDF.
- **Magic** contains media and display controls, RGB settings, Bluetooth profiles, USB output selection, sleep, reset, and bootloader controls.

Mouse is a utility layer used by the trackpad's click remap and is not rendered.

## Keymap diagram

![Keymap](keymap-drawer/go60.svg)

## Layout philosophy

### Design goals

I designed this layout with a few goals in mind, in order of priority:

1. Comfortable symbol layout for programming
2. Reduce needing to move the right hand from the mouse when not typing, for example to only press Enter
3. No significant departure from row staggered, so switching to a laptop keyboard remains effortless
4. Standardize hotkey muscle memory across macOS and Linux
5. Eliminate needing to switch keyboard layouts to type international characters

### No home row modifiers

Home row mods are great for mostly-keyboard workflows where modifiers can always be pressed with the opposite hand. They make less sense to me for workflows with significant mouse usage.

### Ctrl and Cmd

I use Linux naming throughout. When I write “Ctrl,” I mean the secondary modifier: Ctrl on Linux and Command on macOS.

Making the two equivalent is not quite as simple as swapping them based on the OS. See [my keyboard-remapping notes](https://github.com/mgabor3141/dots/blob/main/.docs/keyboard-remapping.md) for more detail.

### Left-hand shortcuts

The placement of Ctrl and Shift allows the most common shortcuts to be typed with only the left hand. Alt is also on the left side. This complements the thumb-activated Nav layer, making the left half a powerful shortcut system on its own.

### Window management

The window-manager key—Super on Linux and Meh (Cmd+Ctrl+Option) on macOS—is a plain key on the left thumb. It is held together with the Nav layer's arrows for directional window switching: workspaces up/down and scrolling windows left/right, with the pinky Shift turning focus actions into window moves. Resizing, floating and direct workspace activation stay in the window manager's own bindings.

I use:

- [AeroSpace](https://github.com/mgabor3141/dots/tree/main/dot_config/aerospace) on macOS
- [Niri](https://github.com/mgabor3141/dots/blob/main/dot_config/niri/config.kdl) on Linux

### Other details

- The Nav layer’s right half fits a full numpad.
- The Symbol layer includes locale-specific keys on the right, avoiding layout switching.
- The Gaming layer removes tap-holds for consistent behavior. The alpha layer remains unmodified for alt-tabbing and chat. WASD games should be rebound to ESDF.
- There is a Caps Word key, because everyone should have one.
- Semicolon and colon are swapped; I do not program in languages that mandate semicolons.
- Mouse 4 and 5 are mapped to the outer reach keys on the base layer. Pressing both is a global microphone mute.

---

### Lighting

The left half's underglow carries a few hints: amber arrows and Home/End on the Nav layer, dim cyan on ESDF while Gaming is active, a red thumb for Caps Word, and on the Function layer one hue per F-key row (F1-F5 sky blue, F11-F15 sage green, F21-F24 orchid; the right-hand F-keys stay dark because only the central half knows the active layer). Hints are drawn the moment the layer changes; they do not wait for an animation frame.

Holding **Magic** shows the status picture while the layer is held: battery bars, the BLE profile pixels, USB state and one pixel per active layer. Releasing Magic takes it away again; there is no timer.

The strip is lit whenever something wants it (hints, the held picture, or a user effect) and the keyboard is awake. On USB it stays lit indefinitely, since the keyboard never deep-sleeps while powered; on battery it goes dark after the idle timeout and the keyboard deep-sleeps after 15 minutes.

## Building and flashing

### Quick start

```bash
./flash.sh                      # build and flash both halves
./flash.sh --no-build           # flash the existing go60.uf2
./flash.sh --notify             # same, with desktop notifications at each step
```

Notifications are opt-in: with `--notify` the script shows one notification per half that it
updates as it goes, and refuses to start when the desktop session cannot show one. Without it, the
progress is printed to the terminal only.

`flash.sh` builds the firmware and then walks through flashing each half. Put each side into bootloader mode when prompted; the script detects the USB drive automatically. If a half is already in bootloader mode, it skips the wait and flashes immediately.

### Build only

```bash
./build.sh                # use the pinned, reviewed firmware revision
./build.sh some-revision  # override it with a commit, branch, or tag
```

The build runs inside Docker using the official `zmkfirmware/zmk-build-arm:4.1` image. ZMK and its west modules are stored in the `go60-zmk-src` Docker volume, while build artifacts go in `go60-build-cache`. The first build fetches everything and takes roughly five minutes; subsequent builds recompile only what changed.

Each build restores and deterministically prepares the conflicting Zephyr and external Cirque driver files, so reusing the source volume does not accumulate patches.

### Build cache

To force a fully clean build:

```bash
docker volume rm go60-zmk-src go60-build-cache
```

### Firmware fork

This config pins reviewed commit [`184df8b6`](https://github.com/mgabor3141/zmk/commit/184df8b63646af16d1cf39914dbfb3686ed78673) from [mgabor3141/zmk:go60-main](https://github.com/mgabor3141/zmk/tree/go60-main), a minimal fork of upstream `zmkfirmware/zmk:main` on Zephyr 4.1. It adds:

- A Go60 board definition ported to the Zephyr 4.1 board structure
- The right-hand thumb pixel-lookup fix
- [petejohanson’s cirque-input-module](https://github.com/petejohanson/cirque-input-module) for trackpad Z-min filtering, which Zephyr 4.1’s built-in driver lacks
- Per-endpoint HID report remapping (`&endpoint_os`), so one keymap works on Linux and macOS
- Per-endpoint default layer (`&default_layer`), persisted in flash
- Per-key RGB underglow layer indicators and a BLE/battery status overlay
- Layer state pushed to the split peripheral, so the right half can show per-key RGB layer hints too
- Bootloader-reset fixes for the Go60

The pin appears in `build.sh`, `Dockerfile`, `build.bat` and `.github/workflows/build.yml`; bump all four together.

`go60-main` tracks upstream `zmkfirmware/zmk:main` by merging it in; the manifest keeps Zephyr at v4.1.0+zmk-fixes, so the upstream commits can be pulled in without changing the build image.

## Repository structure

```text
config/
  go60.keymap      # keymap definition (layer numbers are defined here and
                   # mirrored in the firmware's RGB indicator tables)
  go60.conf        # Kconfig options
build.sh           # build in Docker and output go60.uf2
flash.sh           # build and flash both halves via the USB bootloader
Dockerfile         # build environment
scripts/prepare-west-tree.sh # deterministic shared source preparation
```

## Keymap diagram generation

The diagram is regenerated on every push by the `Draw keymap` workflow using [keymap-drawer](https://github.com/caksoylar/keymap-drawer). The source of truth is [`config/go60.keymap`](config/go60.keymap).

To regenerate the YAML and SVG locally, run `./scripts/draw-keymap.sh` or select the **draw keymap** Zed task. The script uses [`uvx`](https://docs.astral.sh/uv/guides/tools/) to download and cache keymap-drawer, so no project-local Python environment is required.
