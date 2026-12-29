#!/usr/bin/env python3
"""
mems_c2c3_selfcal.py — Standalone 3-Distance Novak Cubic (c2 + c3) MEMS Distortion Self-Calibration.

Separates intrinsic silicon MEMS/ASIC quadratic (c2) and cubic (c3) distortion from transducer
harmonics WITHOUT a calibrated reference microphone by holding transducer drive voltage fixed
and recording at 3 physical distances (e.g., d1 = 2 mm, d2 = 7 mm, d3 = 18 mm -> 12-20 dB SPL swing).

Physics model (sin-phasor convention: sin(wt) -> +1, cos(wt) -> +j):
  Forward microphone nonlinearity:
      y(t) = p(t) + c2 * p(t)^2 + c3 * p(t)^3 + O(p^4)

  With near-field acoustic transfer ratios deconvolved from Novak Synchronized Swept-Sine
  at each distance d_j:
      R2(d_j) = (H1(2*f0, d_j) / H1(f0, d_j)) * exp(-j * angle(H1(f0, d_j)))
      R3(d_j) = (H1(3*f0, d_j) / H1(f0, d_j)) * exp(-j * 2 * angle(H1(f0, d_j)))

  Because transducer drive voltage is frozen, input-referred driver harmonics (H2_in, H3_in)
  are invariant across distance while MEMS distortion scales with local acoustic amplitude A_j:
      H2_meas(d_j) = R2(d_j) * H2_in - (j / 2) * c2 * A_j
      H3_meas(d_j) = R3(d_j) * H3_in - j * c2 * A_j * (R2(d_j) * H2_in) - (1 / 4) * c3 * A_j^2

  Exact time-domain cubic inverse (eliminates O(p^2) and O(p^3) MEMS distortion to O(p^4)):
      p(t) = y(t) - c2 * y(t)^2 + (2 * c2^2 - c3) * y(t)^3

  WCD9395 analog PGA scaling (1.5 dB per step between calibration gain v_ref and target gain v):
      g = 10 ^ ((v_ref - v) * 1.5 / 20)
      c2(v) = c2(v_ref) * g
      c3(v) = c3(v_ref) * g^2

Usage:
  # 1. Run built-in synthetic verification (zero hardware required):
  python3 mems_c2c3_selfcal.py --self-test

  # 2. Solve c2 + c3 from 3-distance tone report JSONs:
  python3 mems_c2c3_selfcal.py --reports mems_d1_2mm_report.json mems_d2_7mm_report.json mems_d3_18mm_report.json \\
      --freq 2003 --out mems_c2c3_cal.json

  # 3. Apply calibrated cubic inverse to any 2-channel 32-bit PCM WAV capture:
  python3 mems_c2c3_selfcal.py --apply-wav raw_192k.wav --cal mems_c2c3_cal.json --mic-vol 8 --out lin_192k.wav
"""
from __future__ import annotations

import argparse
import json
import math
import sys
import wave
from pathlib import Path
from typing import Any

import numpy as np


def db20(val: float) -> float:
    return 20.0 * math.log10(abs(val) + 1e-18)


def ls_complex_tones(x: np.ndarray, sr: float, freqs: list[float]) -> dict[float, complex]:
    """
    Exact least-squares tone demodulator in sin-phasor convention:
      x(t) ~ sum_k [ a_k * sin(2*pi*f_k*t) + b_k * cos(2*pi*f_k*t) ]
    Returns complex phasor (a_k + j * b_k) so sin -> +1 and cos -> +j.
    """
    n = len(x)
    t = np.arange(n, dtype=np.float64) / sr
    cols = [np.ones(n, dtype=np.float64)]
    for f in freqs:
        w = 2.0 * math.pi * f * t
        cols.append(np.sin(w))
        cols.append(np.cos(w))
    design = np.column_stack(cols)
    coef, *_ = np.linalg.lstsq(design, x, rcond=None)
    out: dict[float, complex] = {}
    for idx, f in enumerate(freqs):
        out[f] = complex(float(coef[1 + 2 * idx]), float(coef[2 + 2 * idx]))
    return out


def scale_c2c3_for_pga(
    c2_ref: float,
    c3_ref: float,
    ref_mic_vol: int,
    target_mic_vol: int,
    step_db: float = 1.5,
) -> tuple[float, float]:
    """Scale MEMS (c2, c3) across WCD9395 analog PGA gain settings (1.5 dB/step)."""
    gain = 10.0 ** ((ref_mic_vol - target_mic_vol) * step_db / 20.0)
    return float(c2_ref * gain), float(c3_ref * (gain ** 2))


def apply_cubic_inverse_channel(y: np.ndarray, c2: float, c3: float) -> np.ndarray:
    """Exact O(p^4) time-domain cubic MEMS inverse: p = y - c2*y^2 + (2*c2^2 - c3)*y^3."""
    return y - c2 * (y ** 2) + (2.0 * (c2 ** 2) - c3) * (y ** 3)


def solve_mems_c2c3_single_mic(
    amplitudes: np.ndarray,
    h2_meas: np.ndarray,
    h3_meas: np.ndarray,
    r2_ratios: np.ndarray | None = None,
    r3_ratios: np.ndarray | None = None,
    weights: np.ndarray | None = None,
    prior_c2: float | None = None,
    prior_weight: float = 0.0,
) -> dict[str, Any]:
    """
    Solve (H2_in, c2) and (H3_in, c3) from >= 3 distances at fixed transducer drive.

    Parameters
    ----------
    amplitudes : array of fundamental peak amplitudes A_j at each distance (linear FS)
    h2_meas    : complex normalized 2nd harmonics H2(d_j) in sin-phasor convention
    h3_meas    : complex normalized 3rd harmonics H3(d_j) in sin-phasor convention
    r2_ratios  : optional Novak-deconvolved acoustic ratios R2(d_j) (defaults to 1+0j)
    r3_ratios  : optional Novak-deconvolved acoustic ratios R3(d_j) (defaults to 1+0j)
    weights    : optional per-distance weights (e.g., proportional to linear amplitude / SNR)
    prior_c2   : optional physical prior for c2 (used only when prior_weight > 0)
    prior_weight : weak Tikhonov regularization weight on (c2 - prior_c2)
    """
    A = np.asarray(amplitudes, dtype=np.float64)
    H2 = np.asarray(h2_meas, dtype=np.complex128)
    H3 = np.asarray(h3_meas, dtype=np.complex128)
    if len(A) < 3:
        raise ValueError(f"At least 3 distances are required to separate c2 + c3 cleanly (got {len(A)}).")

    R2 = np.ones_like(H2) if r2_ratios is None else np.asarray(r2_ratios, dtype=np.complex128)
    R3 = np.ones_like(H3) if r3_ratios is None else np.asarray(r3_ratios, dtype=np.complex128)
    w = np.ones_like(A) if weights is None else np.asarray(weights, dtype=np.float64)
    sw = np.sqrt(np.maximum(w, 1e-12))

    # --- Step 1: Quadratic solve H2 = R2 * H2_in - 0.5j * c2 * A ---
    X2 = np.vstack([
        np.column_stack([R2.real, -R2.imag, np.zeros_like(A)]) * sw[:, None],
        np.column_stack([R2.imag,  R2.real, -0.5 * A]) * sw[:, None],
    ])
    y2 = np.concatenate([H2.real * sw, H2.imag * sw])

    if prior_c2 is not None and prior_weight > 0.0:
        X2 = np.vstack([X2, np.array([[0.0, 0.0, math.sqrt(prior_weight)]])])
        y2 = np.concatenate([y2, np.array([math.sqrt(prior_weight) * prior_c2])])

    b2, *_ = np.linalg.lstsq(X2, y2, rcond=None)
    h2_in = complex(float(b2[0]), float(b2[1]))
    c2 = float(b2[2])
    h2_pred = R2 * h2_in - 0.5j * c2 * A
    res2 = H2 - h2_pred

    # --- Step 2: Cubic solve H3 + j*c2*A*(R2*H2_in) = R3 * H3_in - 0.25 * c3 * A^2 ---
    # Subtract exact quadratic cross-product c2 * 2 * p_1 * p_2 before solving c3
    h3_cross = -1j * c2 * A * (R2 * h2_in)
    h3_adj = H3 - h3_cross
    X3 = np.vstack([
        np.column_stack([R3.real, -R3.imag, -0.25 * (A ** 2)]) * sw[:, None],
        np.column_stack([R3.imag,  R3.real, np.zeros_like(A)]) * sw[:, None],
    ])
    y3 = np.concatenate([h3_adj.real * sw, h3_adj.imag * sw])
    b3, *_ = np.linalg.lstsq(X3, y3, rcond=None)
    h3_in = complex(float(b3[0]), float(b3[1]))
    c3 = float(b3[2])
    h3_pred = R3 * h3_in + h3_cross - 0.25 * c3 * (A ** 2)
    res3 = H3 - h3_pred

    return {
        "c2": round(c2, 6),
        "c3": round(c3, 6),
        "H2_in_re": float(h2_in.real),
        "H2_in_im": float(h2_in.imag),
        "H2_in_dbc": round(db20(abs(h2_in)), 2),
        "H3_in_re": float(h3_in.real),
        "H3_in_im": float(h3_in.imag),
        "H3_in_dbc": round(db20(abs(h3_in)), 2),
        "A_dbfs": [round(db20(float(a)), 2) for a in A],
        "res2_dbc": [round(db20(abs(v)), 1) for v in res2],
        "res3_dbc": [round(db20(abs(v)), 1) for v in res3],
    }


def read_wav_s32(path: Path) -> tuple[np.ndarray, int]:
    with wave.open(str(path), "rb") as wf:
        sr = wf.getframerate()
        nch = wf.getnchannels()
        sw = wf.getsampwidth()
        raw = wf.readframes(wf.getnframes())
    if sw == 4:
        arr = np.frombuffer(raw, dtype="<i4").reshape(-1, nch).astype(np.float64) / 2147483648.0
    elif sw == 2:
        arr = np.frombuffer(raw, dtype="<i2").reshape(-1, nch).astype(np.float64) / 32768.0
    else:
        raise ValueError(f"Unsupported WAV sample width: {sw} bytes (expected 2 or 4).")
    return arr, sr


def write_wav_s32(path: Path, data: np.ndarray, sr: int) -> None:
    arr = np.asarray(data, dtype=np.float64)
    if arr.ndim == 1:
        arr = arr[:, None]
    n_frames, nch = arr.shape
    pcm = (np.clip(arr, -0.999999, 0.999999) * 2147483647.0).astype("<i4").tobytes()
    data_bytes = n_frames * nch * 4
    with open(path, "wb") as fh:
        fh.write(
            b"RIFF"
            + (36 + data_bytes).to_bytes(4, "little")
            + b"WAVEfmt "
            + (16).to_bytes(4, "little")
            + (1).to_bytes(2, "little")
            + nch.to_bytes(2, "little")
            + sr.to_bytes(4, "little")
            + (sr * nch * 4).to_bytes(4, "little")
            + (nch * 4).to_bytes(2, "little")
            + (32).to_bytes(2, "little")
            + b"data"
            + data_bytes.to_bytes(4, "little")
        )
        fh.write(pcm)


def solve_from_reports(
    report_paths: list[Path],
    freq_hz: int = 2003,
    novak_ratios_path: Path | None = None,
    prior_weight: float = 0.0,
) -> dict[str, Any]:
    """Solve per-microphone (ADC1, ADC3) c2 and c3 from 3-distance report JSON files."""
    reps = [json.loads(p.read_text(encoding="utf-8")) for p in report_paths]
    novak_map = json.loads(novak_ratios_path.read_text(encoding="utf-8")) if novak_ratios_path else {}
    cal_mic_vol = int(reps[0].get("mic_vol", 12))
    tags = [str(r.get("dist_tag", p.stem)) for r, p in zip(reps, report_paths)]
    f_key = str(freq_hz)

    out: dict[str, Any] = {
        "cal_mic_vol": cal_mic_vol,
        "freq_hz": freq_hz,
        "tags": tags,
        "method": "novak_deconv_cubic_selfcal" if novak_map else "fixed_transfer_cubic_selfcal",
    }

    for mic_name in ("ADC3", "ADC1"):
        As, H2s, H3s, R2s, R3s = [], [], [], [], []
        for idx, rep in enumerate(reps):
            found = None
            for ch in ("L", "R"):
                tv = rep.get("tones", {}).get(ch, {}).get(f_key)
                if tv and tv.get("mic_name") == mic_name:
                    found = tv
                    break
            if found is None:
                continue
            As.append(float(found["A1_lin"]))
            H2s.append(complex(float(found["H2_re"]), float(found["H2_im"])))
            H3s.append(complex(float(found["H3_re"]), float(found["H3_im"])))
            if mic_name in novak_map and idx < len(novak_map[mic_name].get("R2", [])):
                r2_e = novak_map[mic_name]["R2"][idx]
                r3_e = novak_map[mic_name]["R3"][idx]
                R2s.append(complex(r2_e[0], r2_e[1]))
                R3s.append(complex(r3_e[0], r3_e[1]))
            else:
                R2s.append(1.0 + 0.0j)
                R3s.append(1.0 + 0.0j)

        if len(As) >= 3:
            res = solve_mems_c2c3_single_mic(
                np.array(As),
                np.array(H2s),
                np.array(H3s),
                r2_ratios=np.array(R2s),
                r3_ratios=np.array(R3s),
                prior_weight=prior_weight,
            )
            out[mic_name] = res
            print(
                f"  {mic_name} @ mic_vol={cal_mic_vol} ({freq_hz} Hz): "
                f"c2={res['c2']:+.6f}, c3={res['c3']:+.6f} | "
                f"H2_in={res['H2_in_dbc']:+.2f} dBc, H3_in={res['H3_in_dbc']:+.2f} dBc | "
                f"res2={res['res2_dbc']} dBc, res3={res['res3_dbc']} dBc"
            )
    return out


def apply_calibration_to_wav(in_wav: Path, cal_json: Path, mic_vol: int, out_wav: Path) -> None:
    cal = json.loads(cal_json.read_text(encoding="utf-8"))
    ref_mv = int(cal["cal_mic_vol"])
    y, sr = read_wav_s32(in_wav)
    if y.shape[1] < 2:
        raise ValueError(f"Expected 2-channel stereo MEMS WAV (ADC1 ch0, ADC3 ch1), got {y.shape[1]} ch.")
    out = y.copy()
    for ch_idx, mic_name in ((0, "ADC1"), (1, "ADC3")):
        if mic_name not in cal:
            continue
        c2, c3 = scale_c2c3_for_pga(float(cal[mic_name]["c2"]), float(cal[mic_name]["c3"]), ref_mv, mic_vol)
        out[:, ch_idx] = apply_cubic_inverse_channel(out[:, ch_idx], c2, c3)
        print(f"  Applied {mic_name} inverse @ mic_vol={mic_vol}: c2={c2:+.6f}, c3={c3:+.6f}")
    write_wav_s32(out_wav, out, sr)
    print(f"Wrote linearized WAV -> {out_wav}")


def run_self_test() -> int:
    """
    End-to-end synthetic verification of 3-distance Novak cubic c2 + c3 separation
    AND time-domain cubic inverse p = y - c2*y^2 + (2*c2^2 - c3)*y^3.
    """
    print("=== mems_c2c3_selfcal.py synthetic verification ===")
    sr = 192000.0
    f0 = 2003.0
    n = int(0.50 * sr)
    t = np.arange(n, dtype=np.float64) / sr

    # Realistic Y700 MEMS parameters @ mic_vol=12 & low-distortion flagship driver (KATO-class)
    true_c2 = 0.0390
    true_c3 = 0.0520
    true_h2_in = 4.8e-4 * np.exp(1j * math.radians(-18.0))   # -66.4 dBc true driver H2
    true_h3_in = 1.3e-4 * np.exp(1j * math.radians(125.0))   # -77.7 dBc true driver H3

    # 3 physical distances: d1=2mm (-22 dBFS), d2=7mm (-31 dBFS), d3=18mm (-41 dBFS)
    # Include realistic near-field acoustic transfer ratio variations R2(d_j), R3(d_j)
    dists = [
        ("d1_2mm",  0.080, 1.05 * np.exp(1j * math.radians(-8.0)),  1.12 * np.exp(1j * math.radians(14.0))),
        ("d2_7mm",  0.028, 1.00 * np.exp(1j * math.radians(-2.0)),  1.02 * np.exp(1j * math.radians(4.0))),
        ("d3_18mm", 0.009, 0.94 * np.exp(1j * math.radians(+6.0)),  0.91 * np.exp(1j * math.radians(-9.0))),
    ]

    As, H2_raw, H3_raw, R2s, R3s, y_waves = [], [], [], [], [], []
    rng = np.random.default_rng(20261229)

    for tag, A_j, r2, r3 in dists:
        h2_ac = r2 * true_h2_in
        h3_ac = r3 * true_h3_in
        # Pressure waveform at MEMS diaphragm (sin-phasor convention)
        p = (
            A_j * np.sin(2.0 * math.pi * f0 * t)
            + A_j * (h2_ac.real * np.sin(4.0 * math.pi * f0 * t) + h2_ac.imag * np.cos(4.0 * math.pi * f0 * t))
            + A_j * (h3_ac.real * np.sin(6.0 * math.pi * f0 * t) + h3_ac.imag * np.cos(6.0 * math.pi * f0 * t))
        )
        # Forward nonlinear MEMS + ASIC + tiny thermal noise (-130 dBFS)
        y = p + true_c2 * (p ** 2) + true_c3 * (p ** 3) + rng.normal(0.0, 1e-7, size=n)
        y_waves.append(y)

        c = ls_complex_tones(y, sr, [f0, 2.0 * f0, 3.0 * f0])
        c1 = c[f0]
        ph = c1 / abs(c1)
        As.append(abs(c1))
        H2_raw.append(c[2.0 * f0] / (abs(c1) * (ph ** 2)))
        H3_raw.append(c[3.0 * f0] / (abs(c1) * (ph ** 3)))
        R2s.append(r2)
        R3s.append(r3)
        print(
            f"  [raw {tag:>7s}] A1={db20(abs(c1)):+6.2f} dBFS | "
            f"H2_raw={db20(abs(H2_raw[-1])):+6.2f} dBc | H3_raw={db20(abs(H3_raw[-1])):+6.2f} dBc"
        )

    sol = solve_mems_c2c3_single_mic(
        np.array(As), np.array(H2_raw), np.array(H3_raw),
        r2_ratios=np.array(R2s), r3_ratios=np.array(R3s),
    )
    c2_err = abs(sol["c2"] - true_c2) / true_c2 * 100.0
    c3_err = abs(sol["c3"] - true_c3) / true_c3 * 100.0
    print(f"  Solved: c2={sol['c2']:+.6f} (true {true_c2:+.6f}, err {c2_err:.3f}%)")
    print(f"          c3={sol['c3']:+.6f} (true {true_c3:+.6f}, err {c3_err:.3f}%)")
    print(f"          res2={sol['res2_dbc']} dBc | res3={sol['res3_dbc']} dBc")

    # Apply exact time-domain cubic inverse and verify post-inversion driver harmonic invariance!
    h2_rec_list, h3_rec_list = [], []
    for (tag, _A, r2, r3), y in zip(dists, y_waves):
        p_hat = apply_cubic_inverse_channel(y, sol["c2"], sol["c3"])
        c = ls_complex_tones(p_hat, sr, [f0, 2.0 * f0, 3.0 * f0])
        c1 = c[f0]
        ph = c1 / abs(c1)
        h2_in_hat = (c[2.0 * f0] / (abs(c1) * (ph ** 2))) / r2
        h3_in_hat = (c[3.0 * f0] / (abs(c1) * (ph ** 3))) / r3
        h2_rec_list.append(h2_in_hat)
        h3_rec_list.append(h3_in_hat)
        err2_dbc = db20(abs(h2_in_hat - true_h2_in))
        err3_dbc = db20(abs(h3_in_hat - true_h3_in))
        print(
            f"  [inv {tag:>7s}] H2_in={db20(abs(h2_in_hat)):+6.2f} dBc (err {err2_dbc:+6.1f} dBc) | "
            f"H3_in={db20(abs(h3_in_hat)):+6.2f} dBc (err {err3_dbc:+6.1f} dBc)"
        )

    max_err2 = max(db20(abs(h - true_h2_in)) for h in h2_rec_list)
    max_err3 = max(db20(abs(h - true_h3_in)) for h in h3_rec_list)
    assert c2_err < 1.0, f"c2 error too high: {c2_err:.3f}%"
    assert c3_err < 2.0, f"c3 error too high: {c3_err:.3f}%"
    assert max_err2 < -100.0, f"Post-inverse H2 residual too high: {max_err2:.1f} dBc"
    assert max_err3 < -100.0, f"Post-inverse H3 residual too high: {max_err3:.1f} dBc"

    # Also verify WCD9395 1.5 dB/step PGA scaling identity
    c2_v0, c3_v0 = scale_c2c3_for_pga(sol["c2"], sol["c3"], ref_mic_vol=12, target_mic_vol=0)
    expected_g = 10.0 ** (18.0 / 20.0)
    assert abs(c2_v0 / sol["c2"] - expected_g) < 1e-6
    assert abs(c3_v0 / sol["c3"] - expected_g ** 2) < 1e-6

    print(
        f"PASS: c2 err={c2_err:.3f}%, c3 err={c3_err:.3f}%, "
        f"max post-inverse residuals H2={max_err2:.1f} dBc / H3={max_err3:.1f} dBc."
    )
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(
        description="3-Distance Novak Cubic (c2 + c3) MEMS Distortion Self-Calibration"
    )
    ap.add_argument("--self-test", action="store_true", help="Run built-in synthetic ground-truth verification")
    ap.add_argument("--reports", nargs="+", type=Path, help="3+ distance tone report JSON files")
    ap.add_argument("--novak-ratios", type=Path, default=None, help="Optional JSON with Novak R2/R3 complex ratios")
    ap.add_argument("--freq", type=int, default=2003, help="Calibration tone frequency in Hz (default: 2003)")
    ap.add_argument("--prior-weight", type=float, default=0.0, help="Optional weak prior weight (default: 0.0)")
    ap.add_argument("--apply-wav", type=Path, default=None, help="Apply calibration JSON to a 2-ch PCM WAV file")
    ap.add_argument("--cal", type=Path, default=None, help="Calibration JSON for --apply-wav")
    ap.add_argument("--mic-vol", type=int, default=12, help="WCD9395 ADC1/ADC3 PGA volume of input WAV (0..20)")
    ap.add_argument("--out", type=Path, default=None, help="Output path (JSON for --reports, WAV for --apply-wav)")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.self_test:
        return run_self_test()
    if args.apply_wav:
        if not args.cal or not args.out:
            print("ERROR: --apply-wav requires both --cal <cal.json> and --out <out.wav>.", file=sys.stderr)
            return 2
        apply_calibration_to_wav(args.apply_wav, args.cal, args.mic_vol, args.out)
        return 0
    if args.reports:
        if len(args.reports) < 3:
            print("ERROR: --reports requires at least 3 distance JSON files.", file=sys.stderr)
            return 2
        result = solve_from_reports(
            args.reports,
            freq_hz=args.freq,
            novak_ratios_path=args.novak_ratios,
            prior_weight=args.prior_weight,
        )
        if args.out:
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
            print(f"Saved calibration -> {args.out}")
        else:
            print(json.dumps(result, indent=2))
        return 0

    print("Specify --self-test, --reports <d1.json d2.json d3.json>, or --apply-wav <in.wav>.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
