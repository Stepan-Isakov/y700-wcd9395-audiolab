# Qualcomm WCD9395 & FSA4480 Hardware Register and ALSA Mixer Reference

Target hardware: **Lenovo Legion Y700 Gen 3 (`TB321FU`, Snapdragon 8 Gen 3 / `SM8650`)** running **[Armada OS](https://github.com/armada-os/armada) Linux `7.2.6`** ([Y700 Gen 3 port `enij90/armada-tb321fu`](https://github.com/enij90/armada-tb321fu), verified on `v20261119.ded51d5` → `20261210.af373b1`).

> **Included kernel patches:** All 12 audio kernel patches (`01..07` playback Hi-Fi PCM + Dual-Quartz `19.2 / 22.5792 MHz`; `09..13` wideband `192/384 kHz` + `24-in-32 S32_LE` capture + `TX Wideband Mask`) are shipped in [`../kernel_patches/`](../kernel_patches/) alongside [`../scripts/y700-rebuild-audio-kmods`](../scripts/y700-rebuild-audio-kmods) and [`../scripts/y700-load-kmod`](../scripts/y700-load-kmod). AudioReach topology `Lenovo-Y700-TB321FU-tplg.bin` (loaded via `firmware_class.path=/var/local/firmware`) unlocks `MultiMedia1` (`off 17392..17408`) and `MultiMedia3 Capture` (`off 19276`) with format mask `0x404` (`S16_LE | S32_LE`, strictly excluding `S24_LE`) and rate range `8000–384000 Hz`.

---

## 1. Onsemi FSA4480 USB-C Analog Audio Mux (`/dev/i2c-2`)

The Y700 exposes two FSA4480 USB-C analog audio switches on **I2C bus 2**:
- `0x42` — primary USB-C port
- `0x43` — secondary USB-C port

### Key I2C Registers

| Register | Name | Value | Function / Hardware Behavior |
|---|---|---:|---|
| `0x04` | `SWITCH_ENABLE` | `0x99` | Mainline Linux bug state (AGND/SENSE partially disabled -> degraded return path / open ground) |
| `0x04` | `SWITCH_ENABLE` | **`0x9F`** | **Required unlock:** enables L, R, AGND, and SENSE switches simultaneously |
| `0x05` | `SWITCH_SELECT` | **`0x00`** | **CTIA analog audio:** `D-/D+ -> L/R`, `SBU1 -> AGND`, `SBU2 -> MIC/SENSE` |
| `0x05` | `SWITCH_SELECT` | **`0x07`** | **OMTP / flipped passive USB-C adapter:** `D-/D+ -> L/R`, `SBU2 -> AGND`, `SBU1 -> MIC/SENSE` |
| `0x05` | `SWITCH_SELECT` | `0x18` | USB 2.0 data mode (may appear after cold boot with passive adapter already inserted) |

### Orientation & USB-C Reversibility Rule

1. Bits `[4:3]` of register `0x05` indicate analog audio routing when `(reg_0x05 & 0x18) == 0x00`.
2. Flipping a passive USB-C to 3.5 mm adapter swaps `SBU1 <-> SBU2`, inverting whether `0x00` or `0x07` connects `AGND` to the TRS sleeve.
3. **Wrong `0x05` orientation symptom:** L and R drivers float in series across the return path, collapsing stereo separation from `>45 dB` to `1–3 dB` and canceling centered mono vocals by `~34 dB` ("karaoke effect").
4. **Verification:** Drive a low-level 1 kHz probe (`L`, `R`, `L+R`, `L-R`) while recording `ADC2`. Correct 3-pin TRS AGND orientation produces `SUM ≈ (L+R)/2 + 6.02 dB` and electrical `CMRR (SUM vs DIF) = +45…+48 dB` (up to `+60 dB` on high-symmetry over-ear cables). Never blindly overwrite `0x05` without checking polarity.

---

## 2. Qualcomm WCD9395 & LPASS Macro ALSA Mixer Controls (`hw:0`)

### 2.1 Runtime-Safe RX (Headphone DAC / Amplifier) Controls

| ALSA Control (`hw:0`) | Recommended Value | Enum / Range | Purpose |
|---|---|---|---|
| `RX HPH Mode` | **`CLS_AB_LOHIFI`** | **`8`** (kernel `7.2.6`) | Clean linear Class-AB low-noise Hi-Fi mode (replaces Class-H rail tracking) |
| `RX_HPH PWR Mode` | **`LOHIFI`** | `1` | Low-noise analog rail bias |
| `CLSH Switch` | **`0`** (`off`) | `0..1` | Disables dynamic Class-H supply modulation |
| `HPHL_COMP Switch` / `HPHR_COMP Switch` | **`0`** (`off`) | `0..1` | Disables codec compander (removes dynamic gain pumping & noise modulation) |
| `RX_COMP1 Switch` / `RX_COMP2 Switch` | **`0`** (`off`) | `0..1` | Disables LPASS RX macro compander |
| `DSD_L Switch` / `DSD_R Switch` | **`0`** (`off`) | `0..1` | Ensures pure `HIFI_PCM` path (SM8650 ADSP does not feed RX_MACRO DSD0/1) |
| `RX_RX0 Digital Volume` / `RX_RX1 Digital Volume` | **`66` / `76` / `84`** | `0..124` (`84 = 0.0 dB`, `1.0 dB/step`) | Hearing-protection ceiling: `66 = -18 dB`, `76 = -8 dB`, `84 = 0 dB` |
| `HPHL Volume` / `HPHR Volume` | **`<= 20`** | `0..24` (`1.5 dB/step`, `20 = 0.0 dB`) | Analog PGA (`0 = -30 dB`, `20 = 0.0 dB`, `24 = +6.0 dB` boost — clamped `<= 20`) |

#### `RX HPH Mode` Enum Reference (`wcd939x.c` / `lpass-rx-macro.c`, Kernel `7.2.6`)

| Index | Enum Name | Notes |
|---:|---|---|
| `0` | `CLS_H_INVALID` | Invalid |
| `1` | `CLS_H_HIFI` | Class-H Hi-Fi |
| `2` | `CLS_H_LP` | Class-H Low Power |
| `3` | `CLS_AB` | Class-AB |
| `4` | `CLS_H_LOHIFI` | Class-H LoHiFi |
| `5` | `CLS_H_ULP` | Stock Android / UCM ultra-low-power default |
| `6` | `CLS_AB_HIFI` | Class-AB Hi-Fi (used on older UCM/kernel configs) |
| `7` | `CLS_AB_LP` | Class-AB Low Power |
| **`8`** | **`CLS_AB_LOHIFI`** | **Kernel `7.2.6` clean boot / reference Hi-Fi Class-AB low-noise state** |

### 2.2 CRITICAL: SoundWire DP Refcount Trap (Forbidden Runtime Switches)

On SM8650 kernel `7.2.6`, **NEVER toggle the following 6 controls at runtime** once boot/UCM2 has initialized `HIFI_PCM` (`SoundWire Port 9 / WCD9395 DP6`):

| Forbidden Control | Failure Mode if Toggled at Runtime |
|---|---|
| `HPHL Switch` | Corrupts WCD9395 DAPM / SoundWire Data Port refcount |
| `HPHR Switch` | Corrupts WCD9395 DAPM / SoundWire Data Port refcount |
| `HPHL_RDAC Switch` | Tears down / desynchronizes RDAC chopper & DP6 mapping |
| `HPHR_RDAC Switch` | Tears down / desynchronizes RDAC chopper & DP6 mapping |
| `HPH PCM Switch` | Breaks `HIFI_PCM` Port 9 SoundWire stream allocation until reboot |
| `RX_HPH PCM Switch` | Desynchronizes LPASS RX Macro PCM vs PDM SoundWire port state |

> Both `daemon/y700-wcd939x-hifi` and `scripts/wcd9395_lab_mixer.sh` enforce a hard runtime guard that refuses to touch these 6 controls.

### 2.3 TX Capture Controls (`192 kHz` Dual-MEMS & `48 kHz` `ADC2` Shunt)

| ALSA Control (`hw:0`) | Dual MEMS (`192 kHz`) | `ADC2` Shunt (`48 kHz`) | Notes |
|---|---|---|---|
| `TX Wideband Mask` | **`15`** (`0x0F`) | **`0`** | WCD9395 reg `0x3457` (`WCD939X_DIGITAL_CDC_REQ_CTL`) bits `2..5` |
| `AUX_HPF Switch` | **`0`** (`off`) | **`0`** (`off`) | Disables voice-band HPF |
| `TX_AIF1_CAP Mixer DEC0` / `DEC1` | `1` / `1` | `1` / `1` | Enables 2-channel capture |
| `TX_AIF1_CAP Mixer DEC2` / `DEC3` | `0` / `0` | `0` / `0` | Keeps DMA strictly 2-channel |
| `TX DEC0 MUX` / `TX DEC1 MUX` | `SWR_MIC` / `SWR_MIC` | `SWR_MIC` / `SWR_MIC` | SoundWire TX microphone input |
| `TX SMIC MUX0` / `TX SMIC MUX1` | **`SWR_MIC0`** / **`SWR_MIC2`** | **`SWR_MIC1`** / **`SWR_MIC0`** | `ch0=ADC1, ch1=ADC3` vs `ch0=ADC2, ch1=ADC1` |
| `ADC1 MUX` / `ADC2 MUX` / `ADC3 MUX` | `CH1_AMIC1` / — / `CH3_AMIC4` | `CH1_AMIC1` / `CH2_AMIC2` / — | Physical MEMS pinholes (`AMIC1`, `AMIC4`) & headset shunt (`AMIC2`) |
| `ADC1_MIXER` / `ADC2_MIXER` / `ADC3_MIXER Switch` | `1` / `0` / `1` | `1` / `1` / `0` | Routes active ADCs onto SoundWire TX |
| `TX0 MODE` / `TX1 MODE` / `TX2 MODE` | **`ADC_NORMAL`** / — / **`ADC_NORMAL`** | **`ADC_NORMAL`** / **`ADC_NORMAL`** / — | **Fixes `TX0 MODE = 5` (`ADC_ULP1`) bug (`+29 dB` SNR!)** |
| `DEC0 MODE` / `DEC1 MODE` | **`ADC_HIGH_PERF`** / **`ADC_HIGH_PERF`** | **`ADC_HIGH_PERF`** / **`ADC_HIGH_PERF`** | High-performance decimation filter |
| `ADC1` / `ADC2` / `ADC3 Volume` | `0..12` / — / `0..12` | `0` / `18..20` / — | Analog PGA (`0..20`, `1.5 dB/step`) |
| `TX_DEC0 Volume` / `TX_DEC1 Volume` | **`84`** / **`84`** | **`84`** / **`84`** | `0.0 dB` digital unity (`+14 dB` headroom with 24-in-32 `S32_LE`) |
| `MultiMedia3 Mixer TX_CODEC_DMA_TX_3` | `1` | `1` | Connects LPASS TX DMA to ALSA PCM `hw:0,2` |

#### `TXn MODE` Enum Reference (`wcd939x.c`) — Why `TX0 MODE = 5` Fails at `192 kHz`

| Index | Enum Name | Behavior at `192 kHz` Wideband |
|---:|---|---|
| `0` | `ADC_INVALID` | Invalid |
| `1` | `ADC_HIFI` | High-power codec mode |
| `2` | `ADC_LO_HIF` | Low-HiFi |
| **`3`** | **`ADC_NORMAL`** | **Clean sigma-delta modulator; flat noise floor past `60 kHz` (`+29 dB` SNR vs #5)** |
| `4` | `ADC_LP` | Low-power |
| **`5`** | **`ADC_ULP1`** | **Stock UCM2 default — injects `-25 dBFS` 89 kHz sigma-delta noise hump!** |
| `6` | `ADC_ULP2` | Ultra-low-power 2 |

---

## 3. Kernel `7.2.6` vs Older UCM2 / Android Differences

| Subsystem | Stock Android / Older Linux UCM2 | Linux `7.2.6` AudioLab Stack |
|---|---|---|
| `HPHL/HPHR Volume` scale | Android `wcd939x_dlkm.ko` is **inverted** (`0 = +6.0 dB`, `4 = 0.0 dB`, `24 = -30.0 dB`) | Linux mainline is **direct** (`0 = -30.0 dB`, `20 = 0.0 dB`, `24 = +6.0 dB`) |
| `RX HPH Mode` | `CLS_H_ULP` (stock) or `CLS_AB_HIFI` (enum #6) | **`CLS_AB_LOHIFI`** (enum #8) |
| `HIFI_PCM` Port 9 | Upstream `sm8650.dtsi` off-by-one bug put `si=0x31` on Port 8 instead of Port 9 (`DP6`) | Patched `soundwire-qcom.ko` remaps Port 8 -> Port 9 + native `19.2 / 22.5792 MHz` GFMux (`0x06bec0d8`) |
| Capture PCM `hw:0,2` | Locked to `48 kHz / S16_LE`, stereo clones `SWR_MIC0` onto L+R | Unlocked to `8–384 kHz`, **true 24-in-32 `S32_LE`** (`bit_width=24` on `TX_CODEC_DMA_TX_3`), independent `ADC1 + ADC3` |
| `S24_LE` format | Exposed in stock `q6apm-dai.c` | **MUST NOT BE USED** in AudioReach topology (`0x404 = S16_LE \| S32_LE` only; `S24_LE` faults ADSP!) |
| `192 kHz` period alignment | Default `arecord` selects `8160` frames (`42.500 ms`) -> `0.5 ms` drop / `±11.765 Hz` modulation | Mandatory **`--period-size=7680 --buffer-size=30720`** (`40.000 ms`, exact multiple of 1/5/10 ms ADSP & 480-frame step -> `0.000 ppm`, `0.001 rad` jitter) |
| `96 kHz` capture | `LPASS TX_MACRO` `tx_fs_rate = 5` is unstable | Use `48 kHz` (`ADC2`) or `192 kHz` (`MEMS`); avoid `96 kHz` on `hw:0,2` |
| Display EMI & HPF | `164.993 Hz × k` scan comb visible on `ADC2`; `11.5 Hz` analog HPF | Set `/sys/class/backlight/ktz8866-backlight/brightness = 0` (`ADC2` floor drops to `-105.1 dBFS`); analytically deconvolve `H_hpf(f) = jf / (11.5 + jf)` |
| MEMS port cavity mode | Unmodeled | Acoustic resonance at **`27.6–27.8 kHz`** (`Q ≈ 125–170`) shared across all transducers — exclude from driver pole detection |

---

## 4. Measured Output Voltage, SPL Safety & MEMS PGA Calibration Tables

### 4.1 WCD9395 Output Voltage & SPL Ceiling Table (`HPHL/R = 20`, `0.0 dB` Analog)

Verified via invariant acoustic IMD voltmeter against a `1.250 Vrms` reference: `WCD9395` at `RX=84, HPH=20` delivers **`0.600 Vrms`** into a `32 Ω` load (`11.25 mW`).

| Mode (`y700_gain_mode`) | `RX_RX0/1` | `HPHL/R` | Rel. dB | Measured `Vrms` (`32 Ω`) | Power (`32 Ω`) | Peak SPL (`105 dB/V` IEM) | Peak SPL (`112 dB/V` IEM) | Peak SPL (`123 dB/V` IEM) | Use Case |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| **`adc2-inear`** | `66` | `12` | `-30.0 dB` | `0.0190 V` (`0.0053 V` @ `amp=0.28`) | `0.011 mW` | `70.6 dB` (`~59 dB`) | `77.6 dB` (`~66 dB`) | `88.6 dB` (`~77 dB` FS / `~69 dB` sweep) | Gentle in-ear `ADC2 Z(f)` scan |
| **`iem`** (default) | `66` | `<= 20` | `-18.0 dB` | **`0.0755 V`** | `0.178 mW` | `82.6 dB` | `89.6 dB` | `100.6 dB` | Daily IEM hearing protection |
| **`overear`** | `76` | `<= 20` | `-8.0 dB` | **`0.2389 V`** | `1.78 mW` | `92.6 dB` | `99.6 dB` | `110.6 dB` | Desk IEM bench ceiling / moderate over-ears |
| **`full`** | `84` | `<= 20` | `0.0 dB` | **`0.6000 V`** | `11.25 mW` | `100.6 dB` | `107.6 dB` | `118.6 dB` (DANGER!) | Over-ear headphones ONLY |

> **PipeWire Volume Mapping:** On Linux `7.2.6`, PipeWire cubic volume `52057 / 65536` (`79%`, `-6.00 dB`) maps directly to **`HPHL/R = 20` (`0.0 dB` analog)**. Values `> 52057` engage the `+6.0 dB` analog boost (`HPH = 21..24`), which the daemon clamps out.

### 4.2 Measured 3-Distance MEMS Cubic Calibration & PGA Gain Scaling (`1.5 dB/step`)

Reference calibration on Lenovo Legion Y700 Gen 3 at `cal_mic_vol = 12` (`2003 Hz`, Novak-deconvolved 3-distance fit at `d1 = 2 mm`, `d2 = 7 mm`, `d3 = 18 mm` — machine-readable copy shipped in [`../calibration/y700_gen3_reference_mems_c2c3.json`](../calibration/y700_gen3_reference_mems_c2c3.json)):

| Microphone | `mic_vol = 12` (`c2`) | `mic_vol = 12` (`c3`) | `mic_vol = 8` (`c2` / `c3`, `g = 1.9953`) | `mic_vol = 0` (`c2` / `c3`, `g = 7.9433`) | Verified Residuals (`H2` / `H3`) |
|---|---:|---:|---:|---:|---|
| **`ADC1` (`AMIC1`)** | `+0.048474` | `-0.008613` | `+0.096718` / `-0.034289` | `+0.385043` / `-0.543444` | `-89.1…-94.3` / `-96.9…-104.4 dBc` |
| **`ADC3` (`AMIC4`)** | `+0.038626` | `+0.051394` | `+0.077069` / `+0.204603` | `+0.306817` / `+3.242742` | **`-96.2…-121.3`** / `-90.5…-99.8 dBc` |
