# y700-wcd9395-audiolab

**English** | [Русский](README.ru.md)

Hardware unlock, **12 Linux `7.2.6` audio kernel patches**, hearing-protection daemon, and acoustic/electrical impedance metrology toolkit for the **Lenovo Legion Y700 Gen 3 (`TB321FU`, Snapdragon 8 Gen 3 / `SM8650`)** running **[Armada OS](https://github.com/armada-os/armada) Linux `7.2.6`** ([Y700 Gen 3 port `enij90/armada-tb321fu`](https://github.com/enij90/armada-tb321fu), verified on `v20261119.ded51d5` → `20261210.af373b1`) with the **Qualcomm WCD9395** codec and **Onsemi FSA4480** USB-C analog audio mux.

> **Companion repository:** [`twindsp`](https://github.com/Stepan-Isakov/twindsp) — portable C11/Python computational acoustics engine, nonlinear transducer inversion framework, measured `.twin` presets, and full technical paper built on top of measurements from this hardware bench.
>
> **AI-Agent Ready:** Want to replicate this bench on your own Y700 Gen 3 or **any other rooted Android/Linux phone or tablet**? Hand this repository link to your AI coding agent and point it to [`AGENT_GUIDE.md`](AGENT_GUIDE.md).
>
> **AI-Assisted Research & Engineering:** Hardware register analysis, noise/distortion diagnostics, cubic MEMS self-calibration math, and tooling were developed collaboratively with **Gemini Neon**; every hardware behavior and residual floor is verified directly on physical silicon.

---

## Overview

Out of the box, stock Linux UCM2 and Android HAL configurations cripple the Y700 Gen 3 audio subsystem: capture is locked to `48 kHz / S16_LE` with a single MEMS microphone cloned onto both stereo channels, the TX sigma-delta modulator runs in ultra-low-power `ADC_ULP1` mode, headphone playback runs through Class-H companding, and mainline `fsa4480` leaves the analog ground/sense switches partially unconfigured.

By unlocking the underlying SM8650 + WCD9395 + FSA4480 silicon under Armada OS Linux `7.2.6`, a stock consumer tablet + passive USB-C to 3.5 mm adapter becomes a **single-crystal, clock-locked `192 kHz / 32-bit / 0.000 ppm` electro-acoustic and in-ear electrical impedance bench** rivaling $10k+ laboratory audio analyzers:

| Capability | Stock Linux UCM2 | `y700-wcd9395-audiolab` (Armada OS Linux `7.2.6`) |
|---|---|---|
| Playback DAC path | Class-H ULP + Compander, `48 kHz` | `HIFI_PCM` (SoundWire Port 9 / DP6), **`CLS_AB_LOHIFI` (enum #8)**, `CLSH=0`, `COMP=0`, dual-quartz `44.1–384 kHz / S32_LE` |
| Capture PCM (`hw:0,2`) | `48 kHz / S16_LE`, mono `ADC1` cloned | **`192 kHz / 24-in-32 S32_LE`**, **`0.000 ppm`** single-crystal lock (`--period-size=7680` = exact `40.000 ms`) |
| Dual MEMS microphones | `ADC1` only (`TX0 MODE = 5` `ADC_ULP1`) | Independent **`ADC1/AMIC1` + `ADC3/AMIC4`** (`55–60 mm` spacing, `27–40 dB` near-field L/R isolation), **`+29 dB` wideband SNR** |
| MEMS harmonic floor | `~−62 dBc` (ASIC/diaphragm $H_2/H_3$) | **`−89.1…−121.3 dBc`** (`−92.5…−121.3 dBc` at `d1/d2`) after 3-distance Novak cubic `c2 + c3` self-calibration |
| In-ear electrical `Z(f)` | Unavailable | Hidden **`ADC2` current shunt** across FSA4480 AGND (`CMRR +45…+48 dB`, `−105.1 dBFS` floor with backlight off) |
| Real-time PipeWire DSP | None | `96 kHz` stereo LADSPA filter-chain (`twindsp_sink`), **`5.05%` CPU** on Snapdragon 8 Gen 3 |
| Hearing protection | Unclamped (`+6 dB` analog boost) | Hard daemon clamp: `HPH <= 20` (`0 dB` analog) + `iem` (`−18 dB`) / `overear` (`−8 dB`) / `full` (`0 dB`) |

---

## The Five Hardware Discoveries

### 1. FSA4480 USB-C Analog Audio Mux (`I2C bus 2 @ 0x42 / 0x43`)

Both USB-C ports on the Y700 Gen 3 route passive analog headphone audio through Onsemi **FSA4480** switches on `/dev/i2c-2` (`0x42` primary, `0x43` secondary):

- **AGND/SENSE unlock (`reg 0x04 = 0x9F`):** Mainline Linux leaves register `0x04` (`SWITCH_ENABLE`) at `0x99`, leaving the AGND/SENSE path degraded. Writing **`0x04 = 0x9F`** enables `L`, `R`, `AGND`, and `SENSE` simultaneously.
- **Orientation select (`reg 0x05`):** Analog audio mode is active when `(reg_0x05 & 0x18) == 0x00` (cold boots with a passive adapter inserted may start in USB data mode `0x18`).
  - `0x00`: CTIA routing (`SBU1 -> AGND`, `SBU2 -> MIC/SENSE`)
  - `0x07`: OMTP / flipped passive USB-C adapter (`SBU2 -> AGND`, `SBU1 -> MIC/SENSE`)
- **USB-C reversibility invariant:** Flipping a passive USB-C adapter swaps `SBU1 <-> SBU2`. Driving the wrong `0x05` value floats the headphone ground, placing L and R drivers in series and canceling centered mono signals by `~34 dB` ("karaoke effect"). The daemon preserves `reg 0x05` and only enforces `0x04 = 0x9F`; for lab metrology, verify polarity with a quiet electrical `SUM (L+R)` vs `DIF (L-R)` probe before capture.

### 2. Qualcomm WCD9395 Hi-Fi PCM (`CLS_AB_LOHIFI` Enum #8) & the SoundWire DP Refcount Trap

The WCD9395 exposes a dedicated `HIFI_PCM` data path on **SoundWire Port 9 / DP6** (fixing an upstream `sm8650.dtsi` off-by-one bug where `si=0x31` sat on Port 8, paired with native `19.2 MHz` / `22.5792 MHz` dual-quartz switching via LPASS GFMux `0x06bec0d8`).

- **Kernel `7.2.6` linear Class-AB Hi-Fi state:**
  - `RX HPH Mode = CLS_AB_LOHIFI` (**enum #8** on kernel `7.2.6`, superseding `CLS_AB_HIFI` enum #6 on older configs)
  - `RX_HPH PWR Mode = LOHIFI` (enum `#1`)
  - Disable all dynamic supply/gain modulation: `CLSH Switch = 0`, `HPHL_COMP Switch = 0`, `HPHR_COMP Switch = 0`, `RX_COMP1 Switch = 0`, `RX_COMP2 Switch = 0`, `DSD_L/R Switch = 0`.
- **CRITICAL — The SoundWire DP Refcount Trap:**
  On SM8650 kernel `7.2.6`, **NEVER toggle the following controls at runtime**:
  - `HPHL Switch`, `HPHR Switch`
  - `HPHL_RDAC Switch`, `HPHR_RDAC Switch`
  - `HPH PCM Switch`, `RX_HPH PCM Switch`

  Mutating these DAPM/SoundWire switches after boot/UCM2 path bring-up corrupts WCD9395 SoundWire Data Port (DP) reference counts and master-slave port mapping, resulting in silent output or a wedged audio graph until reboot. Both [`daemon/y700-wcd939x-hifi`](daemon/y700-wcd939x-hifi) and [`scripts/wcd9395_lab_mixer.sh`](scripts/wcd9395_lab_mixer.sh) enforce explicit runtime guards that abort if any of these 6 controls is ever passed.

### 3. Dual Wideband `192 kHz` MEMS Mic Unlock (`ADC1/AMIC1` + `ADC3/AMIC4`) & the `TX0 MODE = 5` Fix

Stock UCM2 locks `hw:0,2` to `48 kHz / S16_LE` and routes `SWR_MIC0` (`ADC1`) to both `DEC0` and `DEC1`. Unlocking both edge-mounted silicon MEMS microphones (`55–60 mm` physical separation on the long edge -> `27–40 dB` near-field L/R acoustic isolation) requires:

1. **Dual independent routing:** `ADC1/AMIC1 -> SWR_MIC0 -> DEC0` (ch0) and `ADC3/AMIC4 -> SWR_MIC2 -> DEC1` (ch1), `TX Wideband Mask = 15` (WCD9395 reg `0x3457` bits `2..5`), `AUX_HPF Switch = 0`, `TX_DEC0/1 Volume = 84` (`0.0 dB` unity).
2. **The `TX0 MODE = 5` (`ADC_ULP1`) bug fix (`+29 dB` SNR):** Stock UCM2 leaves `TX0 MODE = 5` (`ADC_ULP1`), whose ultra-low-power sigma-delta modulator injects a massive **`−25 dBFS` noise hump centered near `89 kHz`** when wideband `192 kHz` capture is active. Setting:
   - `TX0 MODE = ADC_NORMAL` (enum `#3`)
   - `TX2 MODE = ADC_NORMAL` (enum `#3`)
   - `DEC0 MODE = ADC_HIGH_PERF` (enum `#2`)
   - `DEC1 MODE = ADC_HIGH_PERF` (enum `#2`)

   eliminates the `89 kHz` sigma-delta quantization hump and recovers **`+29 dB` wideband SNR**, delivering clean acoustic capture past `40–60 kHz` (note: the tablet's physical mic port exhibits a shared Helmholtz cavity resonance at `27.6–27.8 kHz`, `Q ≈ 125–170`, which must be excluded when identifying headphone breakup poles).
3. **True 24-in-32 `S32_LE` and mandatory `40.000 ms` ADSP period alignment:**
   - Setting `bit_width = 24` on `TX_CODEC_DMA_TX_3` with `S32_LE` containers (`0x404` topology mask; never enable `S24_LE`, which faults ADSP) delivers genuine 24-bit capture: `-128.17 dBFS` vs `-103.12 dBFS` (`S16_LE`) at `-30 dB` digital gain, `-175.2 dBFS` FFT floor, and `0.04 dB` amplitude linearity at `-101 dBFS`.
   - At `192 kHz`, default `arecord` chooses `8160` frames (`42.500 ms`), which is not an integer multiple of the `1 ms` ADSP tick (`192` frames), causing a periodic `0.5 ms` sample drop (`±11.765 Hz` modulation). Passing **`--period-size=7680 --buffer-size=30720`** (exact `40.000 ms`, integer multiple of `1/5/10 ms` and `480` frames) eliminates the glitch completely: **`0.000 ppm` drift** (`0` samples over 60–180 s) and `0.001 rad` phase jitter at `5 kHz`.

### 4. Hidden `ADC2` Internal Current/Impedance Shunt (`CMRR +45…+48 dB`)

When a headphone with a passive **3-pin TRS** cable (no inline microphone) is plugged into the USB-C adapter, the return currents of both drivers pass through the FSA4480 `AGND` MOSFET switch ($R_{\text{on}} \approx 50\text{–}65\text{ m}\Omega$, purely resistive past `20 kHz`). Routing `ADC2/AMIC2 -> SWR_MIC1 -> DEC0` at `48 kHz / S32_LE` (`--period-size=1920 --buffer-size=7680`, `TX Wideband Mask = 0`) taps that ground-return voltage directly:

$$V_{\text{sense}}(\omega) \approx R_{\text{on}} \left(\frac{U_L(\omega)}{Z_L(\omega)} + \frac{U_R(\omega)}{Z_R(\omega)}\right)$$

- **100% immune to room noise:** Verified electrical `CMRR (L+R vs L-R) = +44.89…+48.51 dB` on 3-pin TRS IEMs (`+60.74 dB` on over-ear headphones), `drift = 0` samples.
- **Backlight EMI & HPF calibration:** Setting `/sys/class/backlight/ktz8866-backlight/brightness = 0` removes the `164.993 Hz × k` display scan comb, dropping the `ADC2` noise floor to **`−105.1 dBFS`**. The hardware `11.5 Hz` first-order input HPF is analytically inverted via $H_{\text{HPF}}(f) = jf / (11.5 + jf)$.
- **Contactless in-ear biometric `Z(f)` measurement (zero probe microphone in the ear):** At whisper-safe drive (`RX = 66, HPH = 12`, `~69 dB SPL`), subtracting `Z_inear(f)` from `Z_freeair(f)` directly resolves:
  - **`23–50 Hz` ear-tip seal & compliance loading** (`ΔZ = +1.3…+2.8 Ω` when properly sealed)
  - **`4.0–4.4 kHz` front-chamber/nozzle resonance** and `L2–R2` eddy-current impedance parameters
  - **`6.7–8.0 kHz` ear-canal half-wave resonance** (`ΔZ` up to `-4.93 Ω / -15.65%` at `8.0 kHz` and `+5.16 Ω / +16.37%` at `7.2 kHz`, enabling per-ear biometric de-sibilance without inserting any probe microphone). Note from 2-port ABCD theory: on sealed IEMs, the quarter-wave `~4.4 kHz` `|Z|` peak corresponds to an SPL dip, whereas the half-wave `6.7–8.0 kHz` SPL peak maps to a `|Z_inear / Z_freeair|` dip.

### 5. 3-Distance Novak Cubic `c2 + c3` MEMS Self-Calibration (`−89.1…−121.3 dBc`) & `2×2` L/R Swap

Silicon MEMS capsules + ASIC preamplifiers introduce smooth memoryless distortion $y(t) = p(t) + c_2 p(t)^2 + c_3 p(t)^3$ around `−62 dBc` at high near-field SPL — masking flagship transducers whose own THD is `−75…−95 dBc`.

- **3-distance Novak separation (no reference mic needed):** Hold transducer drive voltage fixed (freezing input-referred driver harmonics $H_{2,\text{in}}, H_{3,\text{in}}$) and record at 3 distances (`d1 = 2 mm`, `d2 = 7 mm`, `d3 = 18 mm`, ~12–20 dB SPL swing). Deconvolving each distance's Novak Synchronized Swept-Sine transfer ratios $R_2(d_j), R_3(d_j)$ yields an overdetermined linear system in sin-phasor convention:

  $$H_2^{\text{meas}}(d_j) = R_2(d_j)\,H_{2,\text{in}} - \frac{j}{2}\,c_2\,A_j$$
  $$H_3^{\text{meas}}(d_j) = R_3(d_j)\,H_{3,\text{in}} - j\,c_2\,A_j\big(R_2(d_j)\,H_{2,\text{in}}\big) - \frac{1}{4}\,c_3\,A_j^2$$

- **Exact time-domain cubic inverse (to $O(p^4)$):**

  $$p(t) = y(t) - c_2\,y(t)^2 + \big(2c_2^2 - c_3\big)\,y(t)^3$$

  On Y700 (`mic_vol = 12`, `2003 Hz`), calibrated constants (`ADC3: c2 = +0.038626, c3 = +0.051394`; `ADC1: c2 = +0.048474, c3 = -0.008613`) collapse cross-distance residuals to **`−89.1…−121.3 dBc` (`H2`; `−92.5…−121.3 dBc` at `d1/d2`)** and **`−90.5…−104.4 dBc` (`H3`)**, and scale analytically across any WCD9395 analog PGA gain (`1.5 dB/step`): $c_2(v) = c_2(v_{\text{ref}}) g$, $c_3(v) = c_3(v_{\text{ref}}) g^2$ where $g = 10^{(v_{\text{ref}} - v)\cdot 1.5/20}$.
- **`2×2` L/R swap metrology:** Recording Pose A (`L -> ADC3, R -> ADC1`) and physically swapped Pose B (`R -> ADC3, L -> ADC1`) cancels microphone transfer differences identically:

  $$\frac{H_L(\omega)}{H_R(\omega)} = \sqrt{\frac{H_{L,A}(\omega)}{H_{R,A}(\omega)} \cdot \frac{H_{L,B}(\omega)}{H_{R,B}(\omega)}}$$

  achieving `±0.1 dB` magnitude and `±1°` phase accuracy (verified `0.115 dB` inter-mic repeatability across poses, cleanly isolating a `-0.20…-1.81 dB` moisture-damped nozzle mesh mismatch).

---

## Repository Structure

```text
y700-wcd9395-audiolab/
├── README.md                              # English technical overview (primary)
├── README.ru.md                           # Russian technical mirror
├── AGENT_GUIDE.md                         # AI-agent runbook (Y700 & any rooted phone/tablet)
├── LICENSE                                # MIT License
├── install.sh                             # Idempotent installer / --uninstall / --dry-run
├── kernel_patches/                        # All 12 Linux 7.2.6 audio patches (uniform patch -p1)
│   ├── 01-q6dsp-lpass-ports-384k.patch    # RX/TX Q6AFE ports 8..384 kHz
│   ├── 02-q6apm-dai-384k-s32.patch        # Playback DAI 384 kHz / S32_LE
│   ├── 03-sc8280xp-unlock-rx-be-fixup.patch           # Unlock RX_CODEC_DMA_RX_0 from 48k/S16
│   ├── 04-soundwire-qcom-sm8650-port9-and-native-clk.patch # Port 8->9 fix + 50/64-row framing
│   ├── 05-lpass-rx-macro-native-22m5792-gfmux.patch   # Native 22.5792 MHz + GFMux 0x06bec0d8
│   ├── 06-wcd939x-native-clk-droop-teardown.patch     # 11.2896/9.6 MHz clk & DC droop + teardown
│   ├── 07-wcd939x-sdw-frac-framerate.patch            # Fractional 44.1k SoundWire frame_rate
│   ├── 09-q6apm-dai-capture-384k-s32.patch            # Capture DAI 8..384 kHz / S32_LE / 1..4 ch
│   ├── 10-sc8280xp-unlock-tx-be-fixup.patch           # Unlock TX_CODEC_DMA_TX_3 from 48k/S16
│   ├── 11-lpass-tx-macro-384k-s32-hifi.patch          # S32_LE, 384 kHz, ADC_HIFI + multi-dec mute fix
│   ├── 12-wcd939x-tx-wideband-ctl.patch               # Expose TX Wideband Mask (reg 0x3457 bits 2..5)
│   └── 13-q6apm-lpass-dais-tx-24in32.patch            # True 24-in-32 S32_LE on TX_CODEC_DMA_TX_3
├── calibration/
│   └── y700_gen3_reference_mems_c2c3.json # Author's Y700 Gen 3 unit MEMS c2+c3 calibration (ready for --cal)
├── daemon/
│   └── y700-wcd939x-hifi                  # Sanitized WCD9395 + FSA4480 + hearing-protection daemon
├── systemd/
│   └── y700-wcd939x-hifi.service          # Systemd service unit
├── pipewire/
│   └── filter-chain-twindsp.conf.example  # Real-time 96 kHz PipeWire LADSPA filter-chain template
├── scripts/
│   ├── y700-rebuild-audio-kmods           # Automated 9-module kernel builder (Armada OS 7.2.6)
│   ├── y700-load-kmod                     # Early-boot vermagic-safe POSIX module loader (/etc/kmods)
│   ├── wcd9395_lab_mixer.sh               # Safe ALSA/I2C setup (mems-192k / adc2-48k / safe-restore)
│   └── mems_c2c3_selfcal.py               # Standalone 3-distance Novak cubic c2+c3 self-calibration
└── docs/
    └── WCD9395_REGISTERS_AND_MIXER.md     # FSA4480 + WCD9395 register, enum, topology, Vrms & SPL ref
```

---

## Quick Start

### 0. Build & Install the 12 Audio Kernel Patches (on Armada OS `enij90/armada-tb321fu`)

All 12 audio patches (`01..07` playback Hi-Fi PCM + dual-quartz `19.2 / 22.5792 MHz`, and `09..13` wideband `192 kHz` + `24-in-32 S32_LE` capture + `TX Wideband Mask`) live in [`kernel_patches/`](kernel_patches/). Build all 9 `.ko` modules automatically against your running kernel inside a rootless Fedora container and install them into `/etc/kmods/`:

```bash
chmod +x scripts/y700-rebuild-audio-kmods scripts/y700-load-kmod
sudo install -m 755 scripts/y700-load-kmod /etc/kmods/y700-load-kmod
sudo ./scripts/y700-rebuild-audio-kmods
```

> **Early-boot & topology notes:** Keep `y700-load-kmod` and the `.ko` files in `/etc/kmods` (not `/var`), because `/var` mounts after early `udevd` and missing `wcd939x` delays `pmic-glink -> DisplayPort -> msm DRM`. For full `44.1–384 kHz / S32_LE` playback & capture, also override `Lenovo-Y700-TB321FU-tplg.bin` via `firmware_class.path=/var/local/firmware` (`MultiMedia1 @17392` and `MultiMedia3 Capture @19276` set to mask `0x404 = S16_LE | S32_LE` — **never** `S24_LE`). See [`docs/WCD9395_REGISTERS_AND_MIXER.md`](docs/WCD9395_REGISTERS_AND_MIXER.md).

### 1. Install the Hi-Fi & Hearing-Protection Daemon (on Y700 Armada OS Linux `7.2.6`)

Preview actions safely first with `--dry-run`, then install in default `iem` (`−18 dB`) mode:

```bash
./install.sh --dry-run
sudo ./install.sh --mode iem
```

Check live hardware & mixer status (read-only):

```bash
sudo /var/local/bin/y700-wcd939x-hifi --status
```

Switch hardware ceiling mode (always remove earphones first, and revert to `iem` before plugging sensitive IEMs!):

```bash
echo overear | sudo tee /var/local/etc/y700_gain_mode   # -8 dB  (0.2389 Vrms @ 32 Ohm)
echo full    | sudo tee /var/local/etc/y700_gain_mode   #  0 dB  (0.6000 Vrms @ 32 Ohm — OVER-EAR ONLY!)
echo iem     | sudo tee /var/local/etc/y700_gain_mode   # -18 dB (0.0755 Vrms @ 32 Ohm — SAFE DEFAULT)
```

Uninstall cleanly:

```bash
sudo ./install.sh --uninstall
```

### 2. Configure the Acoustic (`192 kHz`) or Impedance (`48 kHz` `ADC2`) Bench

```bash
# Inspect current FSA4480 registers & WCD9395 mixer state (read-only):
./scripts/wcd9395_lab_mixer.sh status

# Prepare 192 kHz / S32_LE dual wideband MEMS capture (fixes TX0/TX2 MODE = ADC_NORMAL):
sudo ./scripts/wcd9395_lab_mixer.sh mems-192k --rx 76 --hph 20 --mic-vol 8 --blank-backlight
nice -n -10 arecord -D hw:0,2 -f S32_LE -r 192000 -c 2 --period-size=7680 --buffer-size=30720 -d 10 capture_192k.wav

# Prepare gentle in-ear 48 kHz / S32_LE ADC2 impedance scan (enforces RX <= 66, HPH <= 12):
sudo ./scripts/wcd9395_lab_mixer.sh adc2-48k --in-ear --blank-backlight
nice -n -10 arecord -D hw:0,2 -f S32_LE -r 48000 -c 2 --period-size=1920 --buffer-size=7680 -d 15 adc2_inear.wav

# Always restore hearing protection and restart the daemon when done:
sudo ./scripts/wcd9395_lab_mixer.sh safe-restore
```

### 3. Run Standalone 3-Distance Cubic MEMS Self-Calibration

Verify the solver and time-domain inverse on synthetic ground truth (no hardware required):

```bash
python3 scripts/mems_c2c3_selfcal.py --self-test
```

Solve `c2 + c3` from 3-distance tone reports, or apply the attached author-unit reference file ([`calibration/y700_gen3_reference_mems_c2c3.json`](calibration/y700_gen3_reference_mems_c2c3.json)) directly to any stereo `192 kHz` capture WAV:

```bash
# Option A: Solve your own unit's exact c2 + c3 (recommended for < -95 dBc precision)
python3 scripts/mems_c2c3_selfcal.py \
  --reports d1_2mm_report.json d2_7mm_report.json d3_18mm_report.json \
  --freq 2003 --out mems_c2c3_cal.json

# Option B: Linearize immediately using the author's Y700 Gen 3 sample calibration (unit-specific reference)
python3 scripts/mems_c2c3_selfcal.py \
  --apply-wav capture_192k.wav \
  --cal calibration/y700_gen3_reference_mems_c2c3.json \
  --mic-vol 8 --out capture_192k_lin.wav
```

> **Unit-variance & v1.1 audit note:** `calibration/y700_gen3_reference_mems_c2c3.json` retains the original 3-distance Novak baseline verbatim (`cal_mic_vol = 12`, `2003 Hz`). Running `python3 scripts/mems_c2c3_selfcal.py --audit-cal calibration/y700_gen3_reference_mems_c2c3.json` flags the `ADC1 7 mm` standing-wave dip (`−20.3 dB`) and weak `c3` observability (`32.2 / 45.2 dB` below raw `H3` at `A_max ≈ −29 dBFS`). For high-SPL work (`A_max ≈ −13…−22 dBFS`), `calibration/y700_gen3_mems_split_candidate_v11.json` provides a 2-source mixed-products effective inverse validated on `MIC=8` holdout pairs (`−4.43 / −5.81 dB` cubic energy vs. old `+9.16 / +23.04 dB`, live `R RAW H2` predicted to **`0.03 dB`** at `−13.27 dBFS`). Always re-run self-calibration on your own unit with `--reject-dips --weight-mode amp` when capturing `4+` distances.

### 4. Real-Time `96 kHz` PipeWire LADSPA Filter-Chain (`5.05%` CPU)

Copy [`pipewire/filter-chain-twindsp.conf.example`](pipewire/filter-chain-twindsp.conf.example) to `~/.config/pipewire/filter-chain-twindsp.conf`, point `plugin` to your compiled ARM64 `libtwin_dsp_ladspa.so` (built from the companion [`twindsp`](https://github.com/Stepan-Isakov/twindsp) repo), and run it under a systemd user unit with **`CPUAffinity=2-7`**. Pinning to performance cores (Cortex-A720 / X4) prevents the Linux scheduler from migrating PipeWire onto `364 MHz` Cortex-A520 efficiency cores when the display backlight turns off.

---

## Hearing & Hardware Safety

| Mode | `RX_RX0/1` | `HPHL/R` | Measured `Vrms` (`32 Ω`) | Peak SPL @ `123 dB/V` IEM | Intended Use |
|---|---:|---:|---:|---:|---|
| `adc2-inear` | `66` | `12` | `0.0190 V` (`~0.005 V` sweep) | `~69 dB` sweep (`88.6 dB` FS) | Gentle in-ear `ADC2` impedance scan |
| **`iem`** (default) | `66` | `<= 20` | **`0.0755 V`** | `100.6 dB` | Daily IEM hearing protection |
| `overear` | `76` | `<= 20` | **`0.2389 V`** | `110.6 dB` | Desk calibration / moderate over-ear |
| `full` | `84` | `<= 20` | **`0.6000 V`** | `118.6 dB` (**UNSAFE FOR IEM**) | Over-ear headphones only |

1. **Always remove headphones** before running calibration sweeps, switching ceiling modes, or toggling `FSA4480` registers.
2. **Never use `full` (`0 dB`) with sensitive IEMs** — high-sensitivity monitors (`112–123 dB/Vrms`) can cause permanent hearing damage at full output.
3. **Never bypass the SoundWire switch guard** — see [`docs/WCD9395_REGISTERS_AND_MIXER.md`](docs/WCD9395_REGISTERS_AND_MIXER.md) for the complete register map, kernel `7.2.6` enum tables, and PGA scaling reference.

---

## License

Released under the [MIT License](LICENSE).
