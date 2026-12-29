#!/usr/bin/env bash
# install.sh — Idempotent installer / uninstaller for y700-wcd9395-audiolab
# Target: Lenovo Legion Y700 Gen 3 (SM8650 / Linux 7.2.6 / Qualcomm WCD9395 + FSA4480)
#
# Defaults to /var/local/bin so it persists across OSTree / bootc immutable root updates.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFIX="/var/local"
MODE="iem"
AUDIO_USER=""
AUDIO_UID=""
UNINSTALL=0
DRY_RUN=0
ASSUME_YES=0
SERVICE_NAME="y700-wcd939x-hifi.service"
ENV_FILE="/etc/default/y700-wcd939x-hifi"
UNIT_DEST="/etc/systemd/system/${SERVICE_NAME}"

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [OPTIONS]

Options:
  --mode <iem|overear|full>  Initial hardware ceiling mode (default: iem = -18 dB safe cap)
  --user <username>          PipeWire desktop user (default: auto-detected from SUDO_USER / /run/user)
  --uid <uid>                PipeWire desktop UID (default: resolved from --user)
  --prefix <dir>             Install prefix for bin/etc (default: /var/local for OSTree/bootc)
  --uninstall                Stop/disable service and remove installed files
  --dry-run                  Print planned actions without changing the system
  --yes                      Skip interactive safety confirmation prompt
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="${2:-}"
      shift 2
      ;;
    --user)
      AUDIO_USER="${2:-}"
      shift 2
      ;;
    --uid)
      AUDIO_UID="${2:-}"
      shift 2
      ;;
    --prefix)
      PREFIX="${2:-}"
      shift 2
      ;;
    --uninstall)
      UNINSTALL=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --yes|-y)
      ASSUME_YES=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${MODE}" in
  iem|overear|full) ;;
  *)
    echo "ERROR: --mode must be one of: iem, overear, full (got '${MODE}')." >&2
    exit 2
    ;;
esac

run_cmd() {
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] $*"
  else
    "$@"
  fi
}

if [[ "${DRY_RUN}" -eq 0 && "${EUID}" -ne 0 ]]; then
  echo "ERROR: Please run as root (e.g. sudo ./install.sh) or pass --dry-run." >&2
  exit 1
fi

BIN_DIR="${PREFIX}/bin"
ETC_DIR="${PREFIX}/etc"
BIN_DEST="${BIN_DIR}/y700-wcd939x-hifi"
MIXER_DEST="${BIN_DIR}/wcd9395_lab_mixer.sh"
MODE_FILE="${ETC_DIR}/y700_gain_mode"

if [[ "${UNINSTALL}" -eq 1 ]]; then
  echo "=== Uninstalling y700-wcd9395-audiolab ==="
  if command -v systemctl >/dev/null 2>&1; then
    run_cmd systemctl stop "${SERVICE_NAME}" 2>/dev/null || true
    run_cmd systemctl disable "${SERVICE_NAME}" 2>/dev/null || true
  fi
  run_cmd rm -f "${UNIT_DEST}" "${BIN_DEST}" "${MIXER_DEST}" "${ENV_FILE}"
  if command -v systemctl >/dev/null 2>&1; then
    run_cmd systemctl daemon-reload
  fi
  echo "Uninstalled daemon, mixer script, and systemd unit."
  echo "Note: ${MODE_FILE} and any user PipeWire filter-chain configs were preserved."
  exit 0
fi

# Resolve PipeWire desktop user cleanly (never hardcoding any username)
if [[ -z "${AUDIO_USER}" ]]; then
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    AUDIO_USER="${SUDO_USER}"
  elif [[ -d /run/user ]]; then
    for d in /run/user/*; do
      uid_cand="$(basename "$d")"
      if [[ "${uid_cand}" =~ ^[0-9]+$ && "${uid_cand}" -ge 1000 ]]; then
        AUDIO_USER="$(getent passwd "${uid_cand}" | cut -d: -f1 || true)"
        [[ -n "${AUDIO_USER}" ]] && break
      fi
    done
  fi
fi

if [[ -n "${AUDIO_USER}" && -z "${AUDIO_UID}" ]]; then
  AUDIO_UID="$(id -u "${AUDIO_USER}" 2>/dev/null || true)"
fi

echo "========================================================================"
echo "  WARNING — HARDWARE & HEARING SAFETY NOTICE (WCD9395 + FSA4480)"
echo "========================================================================"
echo "  1. This installer targets Lenovo Legion Y700 Gen 3 (SM8650) on Linux."
echo "     It performs raw I2C writes to /dev/i2c-2 (FSA4480 @ 0x42/0x43)"
echo "     and ALSA mixer writes to hw:0 (Qualcomm WCD9395)."
echo "  2. High-sensitivity IEMs (e.g. 123 dB/Vrms) can reach >118 dB SPL"
echo "     at full output. ALWAYS start in '--mode iem' (-18 dB, 0.0755 Vrms)"
echo "     and remove earphones before changing gain modes."
echo "  3. SoundWire DP refcount safety: neither the daemon nor the lab mixer"
echo "     toggles HPHL/R Switch, RDAC Switch, or HPH PCM Switch at runtime."
echo "------------------------------------------------------------------------"
echo "  Install prefix : ${PREFIX}"
echo "  Initial mode   : ${MODE} ($( [[ "${MODE}" == "iem" ]] && echo "-18 dB / 0.0755 Vrms @ 32 Ohm" || ([[ "${MODE}" == "overear" ]] && echo "-8 dB / 0.2389 Vrms @ 32 Ohm" || echo "0 dB / 0.600 Vrms @ 32 Ohm — OVER-EAR ONLY!") ))"
echo "  PipeWire user  : ${AUDIO_USER:-<auto-detect at runtime>} (uid=${AUDIO_UID:-auto})"
echo "========================================================================"

if [[ "${MODE}" == "full" ]]; then
  echo "CAUTION: '--mode full' (0 dB / 0.600 Vrms) is intended for over-ear headphones." >&2
  echo "         DO NOT plug sensitive IEMs in while '--mode full' is active!" >&2
fi

if [[ "${DRY_RUN}" -eq 0 && "${ASSUME_YES}" -eq 0 ]]; then
  read -r -p "Proceed with installation? [y/N] " reply
  case "${reply}" in
    y|Y|yes|YES) ;;
    *)
      echo "Installation cancelled."
      exit 0
      ;;
  esac
fi

# Verify prerequisites (warn in dry-run, fail in real install if critical tools are absent)
for tool in python3 amixer systemctl; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    if [[ "${DRY_RUN}" -eq 1 ]]; then
      echo "[dry-run] Note: '${tool}' not found on this host (required on Y700 target)."
    else
      echo "ERROR: Required command '${tool}' not found." >&2
      exit 1
    fi
  fi
done

run_cmd mkdir -p "${BIN_DIR}" "${ETC_DIR}" /etc/default /etc/systemd/system
run_cmd install -m 0755 "${SCRIPT_DIR}/daemon/y700-wcd939x-hifi" "${BIN_DEST}"
run_cmd install -m 0755 "${SCRIPT_DIR}/scripts/wcd9395_lab_mixer.sh" "${MIXER_DEST}"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[dry-run] Write ${MODE_FILE} = '${MODE}'"
  echo "[dry-run] Write ${ENV_FILE} (Y700_AUDIO_USER='${AUDIO_USER}', Y700_GAIN_MODE_FILE='${MODE_FILE}')"
  echo "[dry-run] Install ${UNIT_DEST} (ExecStart=${BIN_DEST})"
else
  printf '%s\n' "${MODE}" > "${MODE_FILE}"
  chmod 0644 "${MODE_FILE}"

  cat > "${ENV_FILE}" <<EOF
# Managed by y700-wcd9395-audiolab install.sh
Y700_AUDIO_USER=${AUDIO_USER}
Y700_AUDIO_UID=${AUDIO_UID}
Y700_GAIN_MODE_FILE=${MODE_FILE}
Y700_ALSA_CARD=hw:0
Y700_I2C_BUS=/dev/i2c-2
Y700_TWIN_SINK=twindsp_sink
# Optional USB-DAC hearing-protection cap (set raw PipeWire volume > 0 to enable):
# Y700_USB_DAC_VOL_RAW=26214
# Y700_USB_DAC_MATCH=FiiO_K3
EOF
  chmod 0644 "${ENV_FILE}"

  sed "s|^ExecStart=.*|ExecStart=${BIN_DEST}|" \
    "${SCRIPT_DIR}/systemd/y700-wcd939x-hifi.service" > "${UNIT_DEST}"
  chmod 0644 "${UNIT_DEST}"
fi

run_cmd systemctl daemon-reload
run_cmd systemctl enable --now "${SERVICE_NAME}"

echo ""
echo "Installed successfully."
echo "  Status : sudo ${BIN_DEST} --status"
echo "  Logs   : journalctl -u ${SERVICE_NAME} -f"
echo "  Switch : echo overear | sudo tee ${MODE_FILE}   # revert to 'iem' before plugging IEMs!"
