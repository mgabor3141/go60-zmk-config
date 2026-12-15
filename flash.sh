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

# --- Notifications (opt-in with --notify) -------------------------------------
# Off by default: the script then behaves like a plain CLI and only writes to
# stdout. With --notify the desktop is kept informed, and the script refuses to
# start when it cannot do that, instead of flashing silently.
NOTIFY_ENABLED=0
NOTIFY_REQUESTED=0
NOTIFY_ID=""
NOTIFY_LEAVE=0

notify_preflight() {
  if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
    echo "❌ --notify: no desktop session bus (XDG_RUNTIME_DIR/DBUS_SESSION_BUS_ADDRESS unset)." >&2
    exit 1
  fi
  if ! command -v notify-send >/dev/null 2>&1; then
    echo "❌ --notify: notify-send is not installed (libnotify)." >&2
    exit 1
  fi
  if ! command -v gdbus >/dev/null 2>&1; then
    echo "❌ --notify: gdbus is not installed (glib), needed to dismiss notifications." >&2
    exit 1
  fi
  if ! gdbus call --session --dest org.freedesktop.Notifications \
      --object-path /org/freedesktop/Notifications \
      --method org.freedesktop.Notifications.GetServerInformation >/dev/null 2>&1; then
    echo "❌ --notify: no notification server answered on org.freedesktop.Notifications." >&2
    exit 1
  fi
}

_notify_send() {
  local urgency="$1" summary="$2" body="$3" expire="${4:-0}"
  echo ">> [${urgency}] ${summary}: ${body}"
  (( NOTIFY_ENABLED == 1 )) || return 0
  local rc=0
  if [[ -n "${NOTIFY_ID}" ]]; then
    notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -r "${NOTIFY_ID}" \
      -i keyboard-rgb "${summary}" "${body}" >/dev/null 2>&1 || rc=$?
  else
    NOTIFY_ID=$(notify-send -a "${APP_NAME}" -u "${urgency}" -t "${expire}" -p \
      -i keyboard-rgb "${summary}" "${body}" 2>/dev/null) || rc=$?
    echo "   (notification ${NOTIFY_ID})"
  fi
  # A lost notification must not abort a half-flashed keyboard; say so and go on.
  if (( rc != 0 )); then
    echo "⚠️  notification failed (rc=${rc}); continuing. Progress stays on stdout." >&2
    NOTIFY_ENABLED=0
  fi
}

notify_close() {
  if [[ -n "${NOTIFY_ID:-}" ]] && (( NOTIFY_ENABLED == 1 )) && command -v gdbus >/dev/null 2>&1; then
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
HALVES=("right" "left")
for arg in "$@"; do
  case "$arg" in
    --no-build) BUILD=false ;;
    --notify) NOTIFY_REQUESTED=1 ;;
    --no-notify) NOTIFY_REQUESTED=0 ;;
    --right | --left) HALVES=("${arg#--}") ;;
  esac
done

BUILD_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --no-build | --notify | --no-notify | --right | --left) ;;
    *) BUILD_ARGS+=("$arg") ;;
  esac
done

if (( NOTIFY_REQUESTED == 1 )); then
  notify_preflight
  NOTIFY_ENABLED=1
fi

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

# Mount point of a device that is already mounted (the desktop may have
# automounted the bootloader volume); empty when it is not mounted.
existing_mountpoint() {
  lsblk -o LABEL,MOUNTPOINT -rn 2>/dev/null | awk -v l="$1" '$1 == l && $2 != "" { print $2; exit }'
}

# Write the UF2 into the bootloader's FAT, most portable option first:
#   1. an already mounted volume (desktop automount)
#   2. mtools, which needs no mount and no polkit
#   3. udisks mount + cp (needs the desktop session when run over SSH)
write_firmware() {
  local dev="$1" label="$2"
  local mounted

  mounted=$(existing_mountpoint "$label")
  if [[ -n "$mounted" ]]; then
    echo "   Copying to already mounted $mounted"
    cp "$FIRMWARE" "$mounted/" || fail "Copying to $mounted failed."
    echo "   ✓ copied to $mounted"
    return 0
  fi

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

  if ! command -v udisksctl >/dev/null 2>&1; then
    fail "No way to write to $dev: no mounted volume, no mcopy and no udisksctl. Mount it yourself and re-run, or install mtools."
  fi

  echo "   Mounting with udisksctl..."
  udisksctl mount -b "$dev" --no-user-interaction >/tmp/udisks-mount.log 2>&1 || true
  local mountpoint="/run/media/$USER/$label"
  if [[ ! -d "$mountpoint" ]]; then
    fail "Could not mount $dev. udisks said: $(tail -n1 /tmp/udisks-mount.log 2>/dev/null || echo unknown). Run the flash in the desktop session (scripts/session-run.sh), or grant the user udisks rights with a polkit rule."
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
# --right or --left flashes a single half, which is what you want when one of them
# took the update and the other did not.
if [[ " ${HALVES[*]} " == *" right "* ]]; then
  wait_and_flash "GO60RHBOOT" "GO60LHBOOT" "right"
fi
if [[ " ${HALVES[*]} " == *" left "* ]]; then
  wait_and_flash "GO60LHBOOT" "GO60RHBOOT" "left"
fi

if (( ${#HALVES[@]} == 1 )); then
  echo "🎉 Done! The ${HALVES[0]} half is flashed."
else
  echo "🎉 Done! Both halves flashed."
fi
