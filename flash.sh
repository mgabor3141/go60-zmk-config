#!/bin/bash

set -euo pipefail

FIRMWARE="go60.uf2"
TIMEOUT="${FLASH_TIMEOUT:-600}"
APP_NAME="Go60"

# --- Session bus (notifications, udisks) -------------------------------------
# The script is often started over SSH, where these are not inherited. Without
# them notify-send and udisksctl cannot reach the desktop session.
if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "/run/user/$(id -u)" ]]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -n "${XDG_RUNTIME_DIR:-}" && -S "${XDG_RUNTIME_DIR}/bus" ]]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"
fi

# --- Notifications ------------------------------------------------------------
# notify <urgency> <summary> <body> [expire-ms]
# expire 0 keeps the notification on screen until dismissed. All calls replace
# each other (same x-canonical tag) so the desktop shows one flashing status.
notify() {
  local urgency="$1" summary="$2" body="$3" expire="${4:-0}"
  echo ">> [${urgency}] ${summary}: ${body}"
  if [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
    notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" \
      -h string:x-canonical-private-synchronous:go60-flash \
      -i keyboard-rgb "${summary}" "${body}" >/dev/null 2>&1 || true
  fi
}

fail() {
  notify critical "Go60 flashing failed" "$1"
  echo "❌ $1" >&2
  exit 1
}

# --- Parse flags --------------------------------------------------------------
BUILD=true
for arg in "$@"; do
  if [[ "$arg" == "--no-build" ]]; then
    BUILD=false
  fi
done

BUILD_ARGS=()
for arg in "$@"; do
  if [[ "$arg" != "--no-build" ]]; then
    BUILD_ARGS+=("$arg")
  fi
done

# --- Build --------------------------------------------------------------------
if $BUILD; then
  notify normal "Go60: building firmware" "This takes about a minute; the flash prompt follows."
  echo "🔨 Building firmware..."
  if ! ./build.sh "${BUILD_ARGS[@]}"; then
    fail "Build failed."
  fi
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
      "Press the reset button twice on the $name half. Waiting up to $((TIMEOUT / 60)) minutes."
    echo "⌨️  Put the $name half into bootloader mode now..."

    dev=""
    local elapsed=0
    while (( elapsed < TIMEOUT )); do
      local wrong_dev
      wrong_dev=$(find_dev_by_label "$wrong_label")
      if [[ -n "$wrong_dev" ]]; then
        notify critical "Go60: wrong half connected" \
          "Detected $wrong_label. Unplug it and put the $name half in bootloader mode."
        echo ""
        echo "❌ Detected $wrong_label instead of $expected_label!"
        while [[ -n $(find_dev_by_label "$wrong_label") ]]; do
          sleep 1
        done
        echo "   Wrong device removed. Resuming wait for $expected_label..."
      fi

      dev=$(find_dev_by_label "$expected_label")
      if [[ -n "$dev" ]]; then
        break
      fi

      sleep 0.5
      elapsed=$(( elapsed + 1 ))
    done

    [[ -n "$dev" ]] || fail "Timed out waiting for $expected_label (the $name half)."
  fi
  echo "   Found $expected_label at $dev"

  echo "   Mounting..."
  udisksctl mount -b "$dev" --no-user-interaction >/dev/null 2>&1 || true
  local mountpoint="/run/media/$USER/$expected_label"
  [[ -d "$mountpoint" ]] || fail "Could not mount $dev (expected at $mountpoint)."

  echo "   Copying $FIRMWARE → $mountpoint/"
  cp "$FIRMWARE" "$mountpoint/" || fail "Copying to $mountpoint failed."
  sync

  echo "✅ $name half flashed!"
  notify normal "Go60: $name half flashed" "Waiting for the device to disappear..."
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

notify normal "Go60: both halves flashed" "Unplug and replug if a half does not type, then enjoy."
echo "🎉 Done! Both halves flashed."
