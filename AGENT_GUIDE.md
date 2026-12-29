# AI Agent Hardware Bench Runbook (`y700-wcd9395-audiolab`)

> **Purpose:** Give a coding/research AI agent everything it needs to turn either (A) a **Lenovo Legion Y700 Gen 3 (`TB321FU`, Armada OS Linux `7.2.6`)** or (B) **any other rooted Linux / Android smartphone or tablet** into a clock-locked acoustic & electrical impedance measurement bench for [TwinDSP](https://github.com/Stepan-Isakov/twindsp/blob/main/AGENT_GUIDE.md).

---

## 0. Non-Negotiable Safety Invariants (READ FIRST)

Before touching any mixer control, I2C register, or playback command:

1. **NEVER play calibration sweeps or switch output ceiling modes while headphones are on the user's ears.** Require explicit human confirmation that headphones are on the desk before raising output above `iem` (`-18 dB`).
2. **ALWAYS enforce an output ceiling first:**
   - Daily / safe IEM ceiling: `~0.075 Vrms` (`~100 dB SPL` on `123 dB/V` IEMs).
   - Desk measurement ceiling for IEMs: `<= 0.24 Vrms`.
   - In-ear electrical `Z(f)` probe (ONLY when user explicitly wears headphones for biometric scan): `<= 0.02 Vrms` FS (`~0.005 Vrms` sweep ≈ `69 dB SPL`).
   - Full line/over-ear (`>= 0.60 Vrms`): **STRICTLY FORBIDDEN** while sensitive IEMs are connected.
3. **NEVER toggle the 6 forbidden SoundWire DP controls at runtime on SM8650 / WCD9395 kernel `7.2.6`:**
   `HPHL Switch`, `HPHR Switch`, `HPHL_RDAC Switch`, `HPHR_RDAC Switch`, `HPH PCM Switch`, `RX_HPH PCM Switch`. Mutating them after boot corrupts SoundWire Data Port refcounts until reboot.

---

## 1. Fast Path: Lenovo Legion Y700 Gen 3 (`Armada OS Linux 7.2.6`)

Reference OS & device port:
- Upstream Armada OS: `https://github.com/armada-os/armada`
- Y700 Gen 3 (`TB321FU`) port: `https://github.com/enij90/armada-tb321fu` (verified on `v20261119.ded51d5` → `20261210.af373b1`, Linux `7.2.6`)

### 1.0 Build & Install the 12 Audio Kernel Patches (If Starting from Stock Armada OS)
All 12 audio patches (`01..07` playback Hi-Fi PCM + Dual-Quartz `19.2 / 22.5792 MHz` + `09..13` wideband `192 kHz` / `24-in-32 S32_LE` capture + `TX Wideband Mask`) are included in `kernel_patches/` (normalized for uniform `patch -p1`).
```bash
sudo install -m 755 scripts/y700-load-kmod /etc/kmods/y700-load-kmod
sudo ./scripts/y700-rebuild-audio-kmods
# Ensure /etc/modprobe.d/99-y700-hifi-kmods.conf routes the 9 audio modules through /etc/kmods/y700-load-kmod
# and AudioReach topology (Lenovo-Y700-TB321FU-tplg.bin via firmware_class.path=/var/local/firmware)
# sets MultiMedia1 (@17392) and MultiMedia3 Capture (@19276) format mask = 0x404 (S16_LE | S32_LE, NO S24_LE).
```

### 1.1 Verify Hardware & Install Hearing Protection
```bash
./scripts/wcd9395_lab_mixer.sh status
./install.sh --dry-run
sudo ./install.sh --mode iem
```

### 1.2 Capture Modes
- **Dual-MEMS Wideband Acoustic Capture (`192 kHz / 24-in-32 S32_LE / 0.000 ppm`):**
  ```bash
  sudo ./scripts/wcd9395_lab_mixer.sh mems-192k --rx 76 --hph 20 --mic-vol 8 --blank-backlight
  # CRITICAL: --period-size=7680 --buffer-size=30720 (exact 40.000 ms ADSP alignment)
  nice -n -10 arecord -D hw:0,2 -f S32_LE -r 192000 -c 2 \
    --period-size=7680 --buffer-size=30720 -d 10 capture_192k.wav
  ```
- **Linearize MEMS Distortion (`c2 + c3`) Using Author Reference Calibration or Your Own 3-Distance Fit:**
  ```bash
  # Self-test solver math first:
  python3 scripts/mems_c2c3_selfcal.py --self-test

  # Quick start using author's unit reference calibration (re-run 3-distance fit for < -95 dBc on your unit):
  python3 scripts/mems_c2c3_selfcal.py \
    --apply-wav capture_192k.wav \
    --cal calibration/y700_gen3_reference_mems_c2c3.json \
    --mic-vol 8 \
    --out capture_192k_lin.wav
  ```
- **Contactless In-Ear / Desk Electrical Impedance `Z(f)` (`48 kHz / S32_LE`, `ADC2` Ground Shunt):**
  ```bash
  # Requires passive 3-pin TRS headphone cable (no inline mic) + passive USB-C->3.5 mm analog adapter
  sudo ./scripts/wcd9395_lab_mixer.sh adc2-48k --in-ear --blank-backlight
  nice -n -10 arecord -D hw:0,2 -f S32_LE -r 48000 -c 2 \
    --period-size=1920 --buffer-size=7680 -d 15 adc2_inear.wav
  ```
- **Always Restore Hearing Protection When Done:**
  ```bash
  sudo ./scripts/wcd9395_lab_mixer.sh safe-restore
  ```

---

## 2. Generalizing to ANY Rooted Android or Linux Phone / Tablet

An AI agent can turn **any** rooted Android (via `adb shell su` + `tinymix` / `tinycap` / `tinyplay` or Termux root) or mainline Linux mobile device (via `amixer` / `arecord` / `aplay`) into a TwinDSP metrology rig by executing this exact 6-step discovery checklist:

### Step 1: Identify Codec, Analog Mux, and Mixer Controls
- **Linux:** `aplay -l`, `arecord -l`, `amixer -c 0 contents`, `i2cdetect -l`
- **Rooted Android:** `tinymix -D 0`, `cat /proc/asound/cards`, `cat /proc/asound/pcm`, `ls /sys/bus/i2c/devices/`
- Look for:
  1. **Headphone DAC path:** disable Class-H rail tracking (`CLSH`), companders (`COMP`), and voice/DRC filters; switch to linear Class-AB (`CLS_AB` / `CLS_AB_LOHIFI` / `HIFI`); keep analog PGA `<= 0 dB` (`HPH <= 20` on mainline Linux, `>= 4` on inverted Android `wcd939x_dlkm` — **always verify gain scale polarity before playing audio!**).
  2. **USB-C analog mux (if passive USB-C -> 3.5 mm):** check for `FSA4480` / `WCD93xx` / `ET7480` on I2C; verify `AGND` + `SENSE` switches are enabled and orientation matches CTIA vs OMTP (verify with a quiet `L+R` vs `L-R` mono check — wrong orientation causes a `~34 dB` center cancellation "karaoke effect").

### Step 2: Unlock True Stereo Dual-MEMS Capture (Raw, Zero-DSP)
- Most stock Android/Linux profiles clone 1 microphone to both channels or run AEC/NS/AGC voice processing.
- Route two physically separated edge microphones (`AMIC1` + `AMIC3/4`, ideally `>= 50 mm` apart) to independent decimators (`DEC0`, `DEC1`), disable all high-pass filters (`HPF = 0`), set digital decimation gain to unity (`0.0 dB`), and select **high-performance / normal sigma-delta mode** (`ADC_NORMAL` + `ADC_HIGH_PERF` — avoid `ADC_ULP*`, which injects huge ultrasonic quantization humps!).
- On Android, bypass the HAL voice processing completely by opening raw `tinycap` / `AUDIO_SOURCE_UNPROCESSED` directly on the codec TX PCM node.

### Step 3: Verify Bit Depth, Wideband Rate, and Clock Lock (`0.000 ppm`)
1. Test `S32_LE` (24-in-32) vs `S16_LE` by recording silence at `-30 dB` digital gain: true 24-bit drops the noise floor well below `-110 dBFS` (vs `~-103 dBFS` for 16-bit). Never force `S24_LE` on Qualcomm ADSP topologies (`S32_LE` container is required).
2. Test `96 kHz` or `192 kHz` capture with a clean `1 kHz` + `15 kHz` dual tone and check FFT sidebands around the carrier:
   - Periodic sidebands (e.g., `±11.765 Hz`) mean `--period-size` is not an integer multiple of the ADSP `1 ms` / `5 ms` / `10 ms` tick — align `--period-size` to an exact `20 ms` or `40 ms` multiple (`7680` frames @ `192 kHz`, `1920` frames @ `48 kHz`).
   - Measure playback-to-capture sample drift over `>= 30 s` using cross-correlated pilot chirps; confirm `0` samples drift (`0.000 ppm`, shared crystal).
3. Blank the display backlight during low-level capture to eliminate display-driver PWM/scan EMI combs (`165 Hz × k` on Y700), and note any chassis microphone port Helmholtz resonance (`27.6–27.8 kHz` on Y700) so it is excluded from driver pole fitting.

### Step 4: Self-Calibrate the Phone/Tablet MEMS Microphones (`c2 + c3`)
- Consumer MEMS mics distort around `-55` to `-65 dBc` near the nozzle. Do **NOT** assume the phone mic is linear!
- Keep headphone drive voltage frozen, place the headphone at **3 distances** (`d1 ≈ 2 mm`, `d2 ≈ 7 mm`, `d3 ≈ 18 mm`, giving `12–20 dB` SPL swing), record a Novak Synchronized Swept-Sine + `2003 Hz` tone at each distance, and solve `(c2, c3)` using `scripts/mems_c2c3_selfcal.py`:
  - Pass criteria: post-inverse cross-distance `H2` / `H3` residuals `<= -85 dBc` (ideally `-90` to `-120 dBc`).
  - Remember PGA scaling: if calibrated at analog gain `v_ref` and recorded at `v` with step `S dB`, scale `c2(v) = c2(v_ref) * g` and `c3(v) = c3(v_ref) * g^2`, where `g = 10^((v_ref - v) * S / 20)`.

### Step 5: Optional Contactless Electrical Impedance `Z(f)` via Headset Mic / Ground Shunt
- On Qualcomm WCD93xx (and many other codecs with a headset mic ADC tied to the `MIC`/`SENSE`/`AGND` path), routing the headset ADC (`ADC2/AMIC2`) with a passive **3-pin TRS** cable (no inline mic) turns the USB-C mux `AGND` FET (`R_on ≈ 50–65 mΩ`) into a built-in current shunt!
- Verify with a quiet electrical `SUM (L+R)` vs `DIF (L-R)` probe: `CMRR >= +40 dB` proves clean ground-return sensing (100% immune to room noise).
- Measure `Z_inear(f) / Z_freeair(f)` at `~69 dB SPL` to extract ear-tip seal (`23–50 Hz`), `L2-R2` eddy currents, and individual ear-canal `λ/2` resonance (`6.5–8.5 kHz`).

### Step 6: Hand Off Clean Captures to TwinDSP
- Once dual-MEMS `2×2` L/R swap, 3-SPL tone/IMD/creep captures, and optional `Z(f)` captures are linearized by `mems_c2c3_selfcal.py`, pass them directly to the companion **`twindsp`** repository ([`twindsp/AGENT_GUIDE.md`](https://github.com/Stepan-Isakov/twindsp/blob/main/AGENT_GUIDE.md)) to fit the physics model, compile `.twin`, and verify closed-loop acoustic suppression in real time.
