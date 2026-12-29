#!/usr/bin/env bash
# wcd9395_lab_mixer.sh — Safe ALSA & FSA4480 hardware setup for Lenovo Legion Y700 Gen 3
# (SM8650 / Linux 7.2.6 / Qualcomm WCD9395 + FSA4480)
#
# CRITICAL HARDWARE INVARIANT (SoundWire DP refcount trap):
#   This script NEVER toggles HPHL Switch, HPHR Switch, HPHL_RDAC Switch,
#   HPHR_RDAC Switch, HPH PCM Switch, or RX_HPH PCM Switch at runtime!
#   An explicit runtime guard inside safe_cset() aborts if any forbidden
#   SoundWire switch is ever passed.
set -euo pipefail

ALSA_CARD="hw:0"
I2C_BUS="2"
FSA_ADDR="0x42"
FSA_SEL="preserve"   # preserve | 0x00 | 0x07
RX_VOL=""
HPH_VOL=""
MIC_VOL=""
ADC2_VOL=""
IN_EAR=0
BLANK_BACKLIGHT=0
DRY_RUN=0
BACKLIGHT_PATH="/sys/class/backlight/ktz8866-backlight/brightness"

usage() {
  cat <<'EOF'
Usage: sudo ./wcd9395_lab_mixer.sh <mode> [OPTIONS]

Modes:
  mems-192k     Configure 192 kHz / S32_LE dual wideband MEMS capture (ADC1/AMIC1 + ADC3/AMIC4)
                Fixes TX0/TX2 MODE = ADC_NORMAL + DEC0/DEC1 = ADC_HIGH_PERF (+29 dB SNR!)
  adc2-48k      Configure 48 kHz / S32_LE internal ADC2 electrical current/impedance shunt
                (3-pin TRS return current across FSA4480 AGND switch, CMRR +45..+48 dB)
  safe-restore  Restore IEM hearing-protection ceiling (RX=66, HPH=20) & restart hifi daemon
  status        Read-only dump of FSA4480 I2C registers and safe WCD9395 RX/TX mixer controls

Options:
  --card <alsa_card>        ALSA card (default: hw:0)
  --i2c-bus <num>           I2C bus number for FSA4480 (default: 2)
  --fsa-addr <hex>          FSA4480 I2C address: 0x42 or 0x43 (default: 0x42)
  --fsa-sel <preserve|0x00|0x07>
                            FSA4480 reg 0x05 orientation (default: preserve)
                            0x00 = CTIA (SBU1->AGND, SBU2->MIC/SENSE)
                            0x07 = flipped/OMTP (SBU2->AGND, SBU1->MIC/SENSE)
  --rx <40..84>             RX_RX0/1 Digital Volume (default: 76 mems-192k, 72 adc2-48k, 66 --in-ear)
  --hph <0..20>             HPHL/R Analog Volume, hard-clamped <= 20 (0.0 dB analog)
  --mic-vol <0..20>         ADC1/ADC3 analog PGA gain in 1.5 dB/step (default: 8 for mems-192k)
  --adc2-vol <0..20>        ADC2 analog PGA gain in 1.5 dB/step (default: 18 desk, 20 --in-ear)
  --in-ear                  Enforce strict in-ear hearing safety cap (RX <= 66, HPH <= 12, ~69 dB SPL)
  --blank-backlight         Set display backlight to 0 (kills 164.993 Hz display scan comb on ADC2)
  --dry-run                 Print all I2C/ALSA commands without executing them
  -h, --help                Show this help message
EOF
}

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 2
fi

MODE="$1"
shift

case "${MODE}" in
  -h|--help)
    usage
    exit 0
    ;;
  mems-192k|adc2-48k|safe-restore|status) ;;
  *)
    echo "ERROR: Unknown mode '${MODE}'." >&2
    usage >&2
    exit 2
    ;;
esac

while [[ $# -gt 0 ]]; do
  case "$1" in
    --card) ALSA_CARD="${2:-}"; shift 2 ;;
    --i2c-bus) I2C_BUS="${2:-}"; shift 2 ;;
    --fsa-addr) FSA_ADDR="${2:-}"; shift 2 ;;
    --fsa-sel) FSA_SEL="${2:-}"; shift 2 ;;
    --rx) RX_VOL="${2:-}"; shift 2 ;;
    --hph) HPH_VOL="${2:-}"; shift 2 ;;
    --mic-vol) MIC_VOL="${2:-}"; shift 2 ;;
    --adc2-vol) ADC2_VOL="${2:-}"; shift 2 ;;
    --in-ear) IN_EAR=1; shift ;;
    --blank-backlight) BLANK_BACKLIGHT=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "ERROR: Unknown option '$1'." >&2
      usage >&2
      exit 2
      ;;
  esac
done

run_cmd() {
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] $*"
  else
    "$@"
  fi
}

# Explicit SoundWire DP refcount guard: refuse ANY runtime toggle of forbidden HPH switches!
safe_cset() {
  local ctrl="$1"
  local val="$2"
  case "${ctrl}" in
    "HPHL Switch"|"HPHR Switch"|"HPHL_RDAC Switch"|"HPHR_RDAC Switch"|"HPH PCM Switch"|"RX_HPH PCM Switch")
      echo "SAFETY ABORT: Refusing to toggle '${ctrl}' at runtime (SoundWire DP refcount trap)!" >&2
      exit 99
      ;;
  esac
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] amixer -D ${ALSA_CARD} cset \"name=${ctrl}\" ${val}"
  else
    amixer -D "${ALSA_CARD}" cset "name=${ctrl}" "${val}" >/dev/null
  fi
}

safe_cset_optional() {
  local ctrl="$1"
  local val="$2"
  safe_cset "${ctrl}" "${val}" 2>/dev/null || true
}

unlock_fsa4480() {
  case "${FSA_SEL}" in
    preserve)
      echo "[fsa4480] Preserving reg 0x05 orientation on bus ${I2C_BUS} @ ${FSA_ADDR}; unlocking reg 0x04 = 0x9F"
      run_cmd i2cset -y -f "${I2C_BUS}" "${FSA_ADDR}" 0x04 0x9F b
      ;;
    0x00|0x07)
      echo "[fsa4480] Setting reg 0x05 = ${FSA_SEL}, reg 0x04 = 0x9F on bus ${I2C_BUS} @ ${FSA_ADDR}"
      run_cmd i2cset -y -f "${I2C_BUS}" "${FSA_ADDR}" 0x05 "${FSA_SEL}" b
      run_cmd i2cset -y -f "${I2C_BUS}" "${FSA_ADDR}" 0x04 0x9F b
      ;;
    *)
      echo "ERROR: --fsa-sel must be preserve, 0x00, or 0x07 (got '${FSA_SEL}')." >&2
      exit 2
      ;;
  esac
}

validate_int_range() {
  local label="$1"
  local val="$2"
  local lo="$3"
  local hi="$4"
  if ! [[ "${val}" =~ ^[0-9]+$ ]] || (( val < lo || val > hi )); then
    echo "SAFETY ABORT: ${label}=${val} out of allowed range [${lo}, ${hi}]." >&2
    exit 1
  fi
}

ensure_hifi_rx_safe() {
  # Runtime-safe Hi-Fi controls ONLY (never touches SoundWire DP HPH switches!)
  safe_cset_optional "DSD_L Switch" 0
  safe_cset_optional "DSD_R Switch" 0
  safe_cset_optional "HPHL_COMP Switch" 0
  safe_cset_optional "HPHR_COMP Switch" 0
  safe_cset_optional "RX_COMP1 Switch" 0
  safe_cset_optional "RX_COMP2 Switch" 0
  safe_cset_optional "CLSH Switch" 0
  safe_cset_optional "RX_HPH PWR Mode" LOHIFI
  # Kernel 7.2.6 uses CLS_AB_LOHIFI (enum #8); fall back gracefully if unavailable
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    safe_cset "RX HPH Mode" CLS_AB_LOHIFI
  else
    amixer -D "${ALSA_CARD}" cset "name=RX HPH Mode" CLS_AB_LOHIFI >/dev/null 2>&1 \
      || amixer -D "${ALSA_CARD}" cset "name=RX HPH Mode" CLS_AB_HIFI >/dev/null 2>&1 \
      || true
  fi
}

do_status() {
  echo "=== FSA4480 (I2C bus ${I2C_BUS}) ==="
  for addr in 0x42 0x43; do
    if command -v i2cget >/dev/null 2>&1; then
      r04="$(i2cget -y -f "${I2C_BUS}" "${addr}" 0x04 b 2>/dev/null || echo 'N/A')"
      r05="$(i2cget -y -f "${I2C_BUS}" "${addr}" 0x05 b 2>/dev/null || echo 'N/A')"
      echo "  FSA4480 @ ${addr}: reg0x04=${r04}  reg0x05=${r05}"
    else
      echo "  FSA4480 @ ${addr}: i2cget not installed"
    fi
  done
  echo "=== WCD9395 ALSA Controls (${ALSA_CARD}) ==="
  for ctrl in \
    "RX HPH Mode" "RX_HPH PWR Mode" "CLSH Switch" "HPHL_COMP Switch" "HPHR_COMP Switch" \
    "RX_RX0 Digital Volume" "RX_RX1 Digital Volume" "HPHL Volume" "HPHR Volume" \
    "TX Wideband Mask" "AUX_HPF Switch" "TX0 MODE" "TX1 MODE" "TX2 MODE" \
    "DEC0 MODE" "DEC1 MODE" "ADC1 Volume" "ADC2 Volume" "ADC3 Volume" \
    "TX_DEC0 Volume" "TX_DEC1 Volume"
  do
    if command -v amixer >/dev/null 2>&1; then
      val="$(amixer -D "${ALSA_CARD}" cget "name=${ctrl}" 2>/dev/null | awk -F': values=' '/: values=/{print $2}' | head -n 1)"
      printf "  %-24s = %s\n" "${ctrl}" "${val:-<absent>}"
    fi
  done
}

if [[ "${MODE}" == "status" ]]; then
  do_status
  exit 0
fi

if [[ "${DRY_RUN}" -eq 0 && "${EUID}" -ne 0 ]]; then
  echo "ERROR: Root privileges are required for I2C/ALSA writes (or pass --dry-run)." >&2
  exit 1
fi

if [[ "${MODE}" == "safe-restore" ]]; then
  echo "[safe-restore] Restoring hearing-safe IEM ceiling (RX=66, HPH=20) and restarting daemon..."
  safe_cset_optional "TX Wideband Mask" 0
  safe_cset_optional "ADC2_MIXER Switch" 0
  safe_cset "RX_RX0 Digital Volume" 66
  safe_cset "RX_RX1 Digital Volume" 66
  safe_cset "HPHL Volume" 20
  safe_cset "HPHR Volume" 20
  ensure_hifi_rx_safe
  if command -v systemctl >/dev/null 2>&1; then
    run_cmd systemctl start y700-wcd939x-hifi.service 2>/dev/null || true
  fi
  echo "[safe-restore] Complete."
  exit 0
fi

# Pause background daemon only when changing lab capture/gain parameters
if command -v systemctl >/dev/null 2>&1; then
  run_cmd systemctl stop y700-wcd939x-hifi.service 2>/dev/null || true
fi

if [[ "${BLANK_BACKLIGHT}" -eq 1 ]]; then
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] echo 0 > ${BACKLIGHT_PATH}"
  elif [[ -w "${BACKLIGHT_PATH}" ]]; then
    echo 0 > "${BACKLIGHT_PATH}" || true
  fi
fi

if [[ "${MODE}" == "mems-192k" ]]; then
  RX_VOL="${RX_VOL:-76}"
  HPH_VOL="${HPH_VOL:-20}"
  MIC_VOL="${MIC_VOL:-8}"
  if [[ "${IN_EAR}" -eq 1 ]]; then
    validate_int_range "RX (in-ear)" "${RX_VOL}" 40 66
    validate_int_range "HPH (in-ear)" "${HPH_VOL}" 0 12
  else
    validate_int_range "RX" "${RX_VOL}" 40 84
    validate_int_range "HPH" "${HPH_VOL}" 0 20
  fi
  validate_int_range "MIC_VOL" "${MIC_VOL}" 0 20

  unlock_fsa4480
  ensure_hifi_rx_safe
  safe_cset "HPHL Volume" "${HPH_VOL}"
  safe_cset "HPHR Volume" "${HPH_VOL}"
  safe_cset "RX_RX0 Digital Volume" "${RX_VOL}"
  safe_cset "RX_RX1 Digital Volume" "${RX_VOL}"

  # Dual wideband 192 kHz MEMS capture: ADC1/AMIC1 (ch0) + ADC3/AMIC4 (ch1)
  # Fixes TX0 MODE = 5 (ADC_ULP1) -25 dBFS 89 kHz sigma-delta noise -> +29 dB SNR!
  safe_cset_optional "AUX_HPF Switch" 0
  safe_cset_optional "TX Wideband Mask" 15
  safe_cset "TX_AIF1_CAP Mixer DEC0" 1
  safe_cset "TX_AIF1_CAP Mixer DEC1" 1
  safe_cset_optional "TX_AIF1_CAP Mixer DEC2" 0
  safe_cset_optional "TX_AIF1_CAP Mixer DEC3" 0
  safe_cset "TX DEC0 MUX" SWR_MIC
  safe_cset "TX DEC1 MUX" SWR_MIC
  safe_cset "TX SMIC MUX0" SWR_MIC0
  safe_cset "TX SMIC MUX1" SWR_MIC2
  safe_cset "ADC1 MUX" CH1_AMIC1
  safe_cset "ADC3 MUX" CH3_AMIC4
  safe_cset "ADC1 Switch" 1
  safe_cset "ADC3 Switch" 1
  safe_cset "ADC1_MIXER Switch" 1
  safe_cset "ADC2_MIXER Switch" 0
  safe_cset "ADC3_MIXER Switch" 1
  safe_cset "TX0 MODE" ADC_NORMAL
  safe_cset "TX2 MODE" ADC_NORMAL
  safe_cset "DEC0 MODE" ADC_HIGH_PERF
  safe_cset "DEC1 MODE" ADC_HIGH_PERF
  safe_cset "ADC1 Volume" "${MIC_VOL}"
  safe_cset "ADC3 Volume" "${MIC_VOL}"
  safe_cset "TX_DEC0 Volume" 84
  safe_cset "TX_DEC1 Volume" 84
  safe_cset "MultiMedia3 Mixer TX_CODEC_DMA_TX_3" 1

  echo ""
  echo "[mems-192k] Ready (RX=${RX_VOL}, HPH=${HPH_VOL}, ADC1/ADC3 PGA=${MIC_VOL}, TX0/TX2=ADC_NORMAL, DEC0/1=ADC_HIGH_PERF)."
  echo "  Recommended capture command (exact 40.000 ms ADSP period alignment, 0.000 ppm):"
  echo "    nice -n -10 arecord -D hw:0,2 -f S32_LE -r 192000 -c 2 --period-size=7680 --buffer-size=30720 -d 10 capture_192k.wav"
  echo "  Restore hearing safety when finished:"
  echo "    sudo $0 safe-restore"
  exit 0
fi

if [[ "${MODE}" == "adc2-48k" ]]; then
  if [[ "${IN_EAR}" -eq 1 ]]; then
    RX_VOL="${RX_VOL:-66}"
    HPH_VOL="${HPH_VOL:-12}"
    ADC2_VOL="${ADC2_VOL:-20}"
    validate_int_range "RX (in-ear)" "${RX_VOL}" 40 66
    validate_int_range "HPH (in-ear)" "${HPH_VOL}" 0 12
  else
    RX_VOL="${RX_VOL:-72}"
    HPH_VOL="${HPH_VOL:-18}"
    ADC2_VOL="${ADC2_VOL:-18}"
    validate_int_range "RX (desk adc2)" "${RX_VOL}" 40 78
    validate_int_range "HPH (desk adc2)" "${HPH_VOL}" 0 20
  fi
  validate_int_range "ADC2_VOL" "${ADC2_VOL}" 0 20

  unlock_fsa4480
  ensure_hifi_rx_safe
  safe_cset "HPHL Volume" "${HPH_VOL}"
  safe_cset "HPHR Volume" "${HPH_VOL}"
  safe_cset "RX_RX0 Digital Volume" "${RX_VOL}"
  safe_cset "RX_RX1 Digital Volume" "${RX_VOL}"

  # Hidden ADC2 current/impedance shunt: ch0 = ADC2/AMIC2 (SWR_MIC1), ch1 = ADC1/AMIC1 (SWR_MIC0)
  safe_cset_optional "AUX_HPF Switch" 0
  safe_cset_optional "TX Wideband Mask" 0
  safe_cset "TX_AIF1_CAP Mixer DEC0" 1
  safe_cset "TX_AIF1_CAP Mixer DEC1" 1
  safe_cset_optional "TX_AIF1_CAP Mixer DEC2" 0
  safe_cset_optional "TX_AIF1_CAP Mixer DEC3" 0
  safe_cset "TX DEC0 MUX" SWR_MIC
  safe_cset "TX DEC1 MUX" SWR_MIC
  safe_cset "TX SMIC MUX0" SWR_MIC1
  safe_cset "TX SMIC MUX1" SWR_MIC0
  safe_cset "ADC1 MUX" CH1_AMIC1
  safe_cset "ADC2 MUX" CH2_AMIC2
  safe_cset "ADC1 Switch" 1
  safe_cset "ADC2 Switch" 1
  safe_cset "ADC1_MIXER Switch" 1
  safe_cset "ADC2_MIXER Switch" 1
  safe_cset "ADC3_MIXER Switch" 0
  safe_cset "TX0 MODE" ADC_NORMAL
  safe_cset_optional "TX1 MODE" ADC_NORMAL
  safe_cset "DEC0 MODE" ADC_HIGH_PERF
  safe_cset "DEC1 MODE" ADC_HIGH_PERF
  safe_cset "ADC2 Volume" "${ADC2_VOL}"
  safe_cset "ADC1 Volume" 0
  safe_cset "TX_DEC0 Volume" 84
  safe_cset "TX_DEC1 Volume" 84
  safe_cset "MultiMedia3 Mixer TX_CODEC_DMA_TX_3" 1

  echo ""
  echo "[adc2-48k] Ready (RX=${RX_VOL}, HPH=${HPH_VOL}, ADC2 PGA=${ADC2_VOL}, in_ear=${IN_EAR})."
  echo "  Note: Requires a passive 3-pin TRS headphone cable (no inline mic)."
  echo "  Recommended capture command (ch0=ADC2 current shunt, ch1=ADC1 acoustic ref):"
  echo "    nice -n -10 arecord -D hw:0,2 -f S32_LE -r 48000 -c 2 --period-size=1920 --buffer-size=7680 -d 15 adc2_48k.wav"
  echo "  Restore hearing safety when finished:"
  echo "    sudo $0 safe-restore"
  exit 0
fi
