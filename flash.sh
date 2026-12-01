#!/bin/bash

set -euo pipefail

FIRMWARE="go60.uf2"
TIMEOUT="${FLASH_TIMEOUT:-600}"
APP_NAME="Go60"
BOOTLOADER_HINT="hold Magic and tap the outer Shift key on that half"
if (( TIMEOUT >= 60 )); then
  WAIT_DESC="$((TIMEOUT / 60)) minutes"
else
  WAIT_DESC="${TIMEOUT} seconds"
fi

# --- Session bus --------------------------------------------------------------
# Started over SSH, the desktop session bus is not inherited; notify-send,
# gdbus and udisksctl all need it.
if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "/run/user/$(id -u)" ]]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -n "${XDG_RUNTIME_DIR:-}" && -S "${XDG_RUNTIME_DIR}/bus" ]]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"
fi

# --- Notifications -------------------------------------------------------------
# Exactly one notification is on screen at a time:
#   notify_open    closes whatever is shown and starts a new one (new id)
#   notify_update  replaces the current one in place (same id)
#   notify_close   removes it (also on exit, unless the run failed)
NOTIFY_ID=""
NOTIFY_LEAVE=0

_notify_send() {
  local urgency="$1" summary="$2" body="$3" expire="${4:-0}"
  echo ">> [${urgency}] ${summary}: ${body}"
  [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] || return 0
  if [[ -n "${NOTIFY_ID}" ]]; then
    notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -r "${NOTIFY_ID}" \
      -i keyboard-rgb "${summary}" "${body}" >/dev/null 2>&1 || true
  else
    NOTIFY_ID=$(notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -p \
      -i keyboard-rgb "${summary}" "${body}" 2>/dev/null || true)
      echo "   (notification ${NOTIFY_ID})"
  fi
}

notify_close() {
  if [[ -n "${NOTIFY_ID:-}" && -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
    gdbus call --session --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.CloseNotification "${NOTIFY_ID}" \
      >/dev/null 2>&1 || true
  fi
  NOTIFY_ID=""
}

notify_open() {
  notify_close
  _notify_send "$@"
}

notify_update() {
  # Reuses the current notification id; _notify_send opens one if none is shown.
  _notify_send "$@"
}

cleanup_notifications() {
  (( NOTIFY_LEAVE == 0 )) && notify_close
}
trap cleanup_notifications EXIT INT TERM

fail() {
  notify_open critical "Go60 flashing failed" "$1"
  NOTIFY_LEAVE=1   # leave the error visible after the script exits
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
  notify_open normal "Go60: building firmware" "About a minute; the flash prompt follows."
  echo "🔨 Building firmware..."
  ./build.sh "${BUILD_ARGS[@]}" || fail "Build failed."
  [[ -f "$FIRMWARE" ]] || fail "Build reported success but $FIRMWARE is missing."
  echo "✅ Build complete: $FIRMWARE"
  notify_close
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
      echo "   mtools cannot read the FAT on $dev; falling back to udisks"
    fi
  fi

  echo "   Mounting with udisksctl..."
  udisksctl mount -b "$dev" --no-user-interaction >/tmp/udisks-mount.log 2>&1 || true
  local mountpoint="/run/media/$USER/$label"
  if [[ ! -d "$mountpoint" ]]; then
    fail "Could not mount $dev. udisks said: $(tail -n1 /tmp/udisks-mount.log 2>/dev/null || echo unknown). Either run the flash in the desktop session (scripts/session-run.sh), or grant the user udisks rights with a polkit rule."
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
    notify_open normal "Go60: flashing the $name half" "Found $expected_label at $dev."
    echo "⌨️  $name half already in bootloader mode ($expected_label at $dev)"
  else
    notify_open critical "Go60: put the $name half in bootloader mode" \
      "${BOOTLOADER_HINT} (or double-press its reset button). Waiting up to ${WAIT_DESC}."
    echo "⌨️  Put the $name half into bootloader mode now..."

    dev=""
    local elapsed=0
    while (( elapsed < TIMEOUT )); do
      local wrong_dev
      wrong_dev=$(find_dev_by_label "$wrong_label")
      if [[ -n "$wrong_dev" ]]; then
        notify_update critical "Go60: wrong half connected" \
          "Detected $wrong_label. Disconnect it and put the $name half in bootloader mode."
        echo "❌ Detected $wrong_label instead of $expected_label!"
        while [[ -n $(find_dev_by_label "$wrong_label") ]]; do
          sleep 1
        done
        echo "   Wrong device removed. Resuming wait for $expected_label..."
        notify_update critical "Go60: put the $name half in bootloader mode" \
          "${BOOTLOADER_HINT} (or double-press its reset button). Waiting up to ${WAIT_DESC}."
      fi

      dev=$(find_dev_by_label "$expected_label")
      [[ -n "$dev" ]] && break

      sleep 0.5
      elapsed=$(( elapsed + 1 ))
    done

    [[ -n "$dev" ]] || fail "Timed out waiting for $expected_label (the $name half)."
    notify_update normal "Go60: flashing the $name half" "Found $expected_label at $dev."
  fi
  echo "   Found $expected_label at $dev"

  write_firmware "$dev" "$expected_label"
  sync
  notify_update normal "Go60: $name half flashed" "Waiting for the device to reboot."

  echo "✅ $name half flashed!"
  echo "   Waiting for device to disconnect..."
  while [[ -n $(find_dev_by_label "$expected_label") ]]; do
    sleep 0.5
  done
  sleep 1
  notify_close
  echo
}

# --- Main ---------------------------------------------------------------------
wait_and_flash "GO60RHBOOT" "GO60LHBOOT" "right"
wait_and_flash "GO60LHBOOT" "GO60RHBOOT" "left"

echo "🎉 Done! Both halves flashed."
