#!/bin/bash

set -euo pipefail

FIRMWARE="go60.uf2"
TIMEOUT="${FLASH_TIMEOUT:-600}"
APP_NAME="Go60"
BOOTLOADER_HINT="hold Magic and tap the outer Shift key on that half"

# --- Session bus --------------------------------------------------------------
# Started over SSH, the desktop session bus is not inherited; notify-send,
# gdbus and udisksctl all need it.
if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "/run/user/$(id -u)" ]]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -n "${XDG_RUNTIME_DIR:-}" && -S "${XDG_RUNTIME_DIR}/bus" ]]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"
fi

NOTIFY_ID=""

# notify <urgency> <summary> <body> [expire-ms]
# The first call claims a notification id, later calls replace it, and the trap
# below closes it when the script ends, so the desktop shows one status line
# rather than a pile of notifications.
notify() {
  local urgency="$1" summary="$2" body="$3" expire="${4:-0}"
  echo ">> [${urgency}] ${summary}: ${body}"
  [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] || return 0
  if [[ -z "${NOTIFY_ID}" ]]; then
    NOTIFY_ID=$(notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -p \
      -i keyboard-rgb "${summary}" "${body}" 2>/dev/null || true)
  else
    notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -r "${NOTIFY_ID}" \
      -i keyboard-rgb "${summary}" "${body}" >/dev/null 2>&1 || true
  fi
}

close_notify() {
  if [[ -n "${NOTIFY_ID:-}" && -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
    gdbus call --session --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.CloseNotification "${NOTIFY_ID}" \
      >/dev/null 2>&1 || true
  fi
}
trap close_notify EXIT INT TERM

fail() {
  notify critical "Go60 flashing failed" "$1"
  echo "❌ $1" >&2
  exit 1
}

# --- Flags --------------------------------------------------------------------
BUILD=true
for arg in "$@"; do
  [[ "$arg" == "--no-build" ]] && BUILD=false
done

BUILD_ARGS=()
for arg in "$@"; do
  [[ "$arg" != "--no-build" ]] && BUILD_ARGS+=("$arg")
done

# --- Build --------------------------------------------------------------------
if $BUILD; then
  notify normal "Go60: building firmware" "About a minute; the flash prompt follows."
  echo "🔨 Building firmware..."
  ./build.sh "${BUILD_ARGS[@]}" || fail "Build failed."
  [[ -f "$FIRMWARE" ]] || fail "Build reported success but $FIRMWARE is missing."
  echo "✅ Build complete: $FIRMWARE"
  echo
else
  [[ -f "$FIRMWARE" ]] || fail "$FIRMWARE not found. Build first, or drop --no-build."
  echo "⏭️  Skipping build (--no-build). Using existing $FIRMWARE"
  echo
fi

# --- Helpers ------------------------------------------------------------------

find_dev_by_label() {
  lsblk -o NAME,LABEL -rn 2>/dev/null | awk -v l="$1" '$2 == l { print "/dev/" $1; exit }'
}

# Write the UF2 into the bootloader's FAT. mtools is tried first because it
# needs no mount and no polkit, which matters when this runs over SSH (a
# udisks mount from an SSH session is not an "active" polkit subject).
write_firmware() {
  local dev="$1" label="$2"

  if command -v mcopy >/dev/null 2>&1 && [[ -w "$dev" ]]; then
    if mdir -i "$dev" :: >/dev/null 2>&1; then
      echo "   Writing over $dev with mcopy (no mount)"
      if mcopy -o -i "$dev" "$FIRMWARE" ::; then
        echo "   ✓ wrote $FIRMWARE"
        return 0
      fi
      echo "   mcopy failed; falling back to udisks mount"
    else
      echo "   mtools cannot read the FAT on $dev (permissions?); falling back to udisks"
    fi
  fi

  echo "   Mounting with udisksctl..."
  udisksctl mount -b "$dev" --no-user-interaction >/tmp/udisks-mount.log 2>&1 || true
  local mountpoint="/run/media/$USER/$label"
  if [[ ! -d "$mountpoint" ]]; then
    fail "Could not mount $dev. udisks said: $(tail -n1 /tmp/udisks-mount.log 2>/dev/null || echo unknown). Either grant the user udisks rights with a polkit rule, or run the flash from a terminal in the desktop session."
  fi
  cp "$FIRMWARE" "$mountpoint/" || fail "Copying to $mountpoint failed."
  echo "   ✓ copied to $mountpoint"
}

wait_and_flash() {
  local expected_label="$1"
  local wrong_label="$2"
  local name="$3"
  local dev

  dev=$(find_dev_by_label "$expected_label")
  if [[ -n "$dev" ]]; then
    notify normal "Go60: $name half is ready" "Found $expected_label at $dev. Flashing now."
    echo "⌨️  $name half already in bootloader mode ($expected_label at $dev)"
  else
    notify critical "Go60: put the $name half in bootloader mode" \
      "${BOOTLOADER_HINT} (or double-press its reset button). Waiting up to $((TIMEOUT / 60)) minutes."
    echo "⌨️  Put the $name half into bootloader mode now..."

    dev=""
    local elapsed=0
    while (( elapsed < TIMEOUT )); do
      local wrong_dev
      wrong_dev=$(find_dev_by_label "$wrong_label")
      if [[ -n "$wrong_dev" ]]; then
        notify critical "Go60: wrong half connected" \
          "Detected $wrong_label. Disconnect it and put the $name half in bootloader mode."
        echo "❌ Detected $wrong_label instead of $expected_label!"
        while [[ -n $(find_dev_by_label "$wrong_label") ]]; do
          sleep 1
        done
        echo "   Wrong device removed. Resuming wait for $expected_label..."
      fi

      dev=$(find_dev_by_label "$expected_label")
      [[ -n "$dev" ]] && break

      sleep 0.5
      elapsed=$(( elapsed + 1 ))
    done

    [[ -n "$dev" ]] || fail "Timed out waiting for $expected_label (the $name half)."
  fi
  echo "   Found $expected_label at $dev"

  write_firmware "$dev" "$expected_label"
  sync

  echo "✅ $name half flashed!"
  notify normal "Go60: $name half flashed" "Waiting for the device to reboot..."
  echo "   Waiting for device to disconnect..."
  while [[ -n $(find_dev_by_label "$expected_label") ]]; do
    sleep 0.5
  done
  sleep 1
  echo
}

# --- Main ---------------------------------------------------------------------
wait_and_flash "GO60RHBOOT" "GO60LHBOOT" "right"
wait_and_flash "GO60LHBOOT" "GO60RHBOOT" "left"

notify normal "Go60: both halves flashed" "New firmware is running. Type on both halves to confirm."
echo "🎉 Done! Both halves flashed."
