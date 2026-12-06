#!/usr/bin/env python3
"""A/V analysis for screen recorder test files. Usage: analyze.py file.mp4"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

import numpy as np

SR = 48000
TONES = (440.0, 1000.0, 2000.0)


def run_tool(args):
    return subprocess.run(args, capture_output=True, check=False)


def probe(media):
    out = run_tool(["ffprobe", "-v", "error", "-show_entries",
                    "stream=index,codec_type,codec_name,sample_rate,channels,start_time,duration,nb_frames,r_frame_rate,width,height",
                    "-of", "json", media]).stdout
    return json.loads(out)["streams"]


def decode_audio(media):
    raw = run_tool(["ffmpeg", "-v", "error", "-i", media, "-map", "0:a:0", "-f", "f32le", "-ac", "2", "-ar", str(SR), "-"]).stdout
    return np.frombuffer(raw, dtype=np.float32).reshape(-1, 2)


def parse_yavg(log):
    times, vals, current = [], [], None
    for line in log.splitlines():
        if "pts_time:" in line:
            current = float(line.split("pts_time:")[1].split()[0])
        elif "YAVG=" in line and current is not None:
            times.append(current)
            vals.append(float(line.split("YAVG=")[1]))
    return np.array(times), np.array(vals)


def group_starts(hits, min_gap):
    starts, last = [], None
    for hit in hits:
        if last is None or hit - last > min_gap:
            starts.append(float(hit))
        last = hit
    return starts


def flash_times(media):
    log = run_tool(["ffmpeg", "-v", "info", "-i", media, "-map", "0:v:0", "-vf",
                    "signalstats,metadata=print:key=lavfi.signalstats.YAVG", "-f", "null", "-"]).stderr.decode()
    times, vals = parse_yavg(log)
    return group_starts(times[vals > 128], 0.2) if len(vals) else []


def fit(segment, t, freqs, dc=True):
    cols = [np.ones(len(segment))] if dc else []
    for f in freqs:
        cols += [np.sin(2 * np.pi * f * t), np.cos(2 * np.pi * f * t)]
    basis = np.stack(cols, 1)
    coef = np.linalg.lstsq(basis, segment, rcond=None)[0]
    return coef, basis @ coef


def window_stats(mono, a_start):
    win = int(0.02 * SR)
    snrs, rmss, starts = [], [], []
    for i in range(len(mono) // win):
        seg = mono[i * win:(i + 1) * win].astype(np.float64)
        t = (np.arange(win) + i * win) / SR
        model = fit(seg, t, TONES)[1]
        sig = np.sqrt(np.mean(model ** 2)) + 1e-12
        noise = np.sqrt(np.mean((seg - model) ** 2)) + 1e-12
        snrs.append(20 * np.log10(sig / noise))
        rmss.append(np.sqrt(np.mean(seg ** 2)))
        starts.append(i * win / SR + a_start)
    snrs, rmss, starts = np.array(snrs), np.array(rmss), np.array(starts)
    keep = (starts > a_start + 0.3) & (starts < a_start + len(mono) / SR - 0.3)
    s_m, r_m = snrs[keep], rmss[keep]
    return {
        "windows_20ms": int(keep.sum()),
        "snr_db_median": round(float(np.median(s_m)), 1),
        "snr_db_p5": round(float(np.percentile(s_m, 5)), 1),
        "windows_snr_below_20db": int((s_m < 20).sum()),
        "windows_silent_rms_below_0.01": int((r_m < 0.01).sum()),
    }


def tone_amp(mono, a_start, freq, lo, hi):
    i0, i1 = max(int((lo - a_start) * SR), 0), max(int((hi - a_start) * SR), 0)
    seg = mono[i0:i1].astype(np.float64)
    if len(seg) < SR // 10:
        return None
    coef = fit(seg, (np.arange(len(seg)) + i0) / SR, (freq,), dc=False)[0]
    return round(float(np.hypot(*coef)), 4)


def drift_ms(mono):
    phases = []
    for k in range(int(len(mono) / SR)):
        seg = mono[k * SR:(k + 1) * SR].astype(np.float64)
        coef = fit(seg, (np.arange(SR) + k * SR) / SR, (1000.0,), dc=False)[0]
        phases.append(np.arctan2(coef[1], coef[0]))
    if len(phases) <= 2:
        return None
    ph = np.unwrap(np.array(phases))
    return [round(float(z), 3) for z in (ph - ph[0]) / (2 * np.pi * 1000) * 1000]


def beep_times(mono, a_start):
    t = np.arange(len(mono)) / SR
    kernel = np.ones(int(0.002 * SR)) / int(0.002 * SR)
    i_part = np.convolve(mono * np.sin(2 * np.pi * 2000 * t), kernel, "same")
    q_part = np.convolve(mono * np.cos(2 * np.pi * 2000 * t), kernel, "same")
    env = 2 * np.sqrt(i_part ** 2 + q_part ** 2)
    return group_starts(np.nonzero(env > 0.12)[0] / SR + a_start, 0.5)


def av_sync(media, mono, a_start):
    flashes = flash_times(media)
    beeps = beep_times(mono, a_start)
    pairs = [bt - ft for ft in flashes for bt in beeps if abs(bt - ft) < 0.5]
    return {
        "flash_times_s": [round(z, 3) for z in flashes],
        "beep_times_s": [round(z, 3) for z in beeps],
        "av_offset_ms_audio_minus_video": [round(float(p) * 1000, 1) for p in pairs],
    }


def analyze_media(media, label):
    streams = probe(media)
    audio = next((s for s in streams if s["codec_type"] == "audio"), None)
    video = next((s for s in streams if s["codec_type"] == "video"), None)
    res = {"file": label, "streams": streams}
    if audio is None:
        res["error"] = "no audio stream"
        return res
    x = decode_audio(media)
    mono = x.mean(axis=1)
    a_start = float(audio.get("start_time", 0) or 0)
    res.update({
        "audio_seconds_decoded": len(mono) / SR,
        "audio_duration": float(audio.get("duration", 0) or 0),
        "audio_start": a_start,
        "peak": float(np.abs(x).max()),
        "clipped_samples": int((np.abs(x) >= 0.999).sum()),
    })
    if video:
        res["video_duration"] = float(video.get("duration", 0) or 0)
        res["video_start"] = float(video.get("start_time", 0) or 0)
    res.update(window_stats(mono, a_start))
    clean_max = sum(0.25 * 2 * np.pi * f / SR for f in TONES) * 1.5
    res["click_samples_d1_over_clean_max"] = int((np.abs(np.diff(mono)) > max(clean_max, 0.05)).sum())
    res["tone_amp"] = {f"{int(f)}Hz@{lo}-{hi}s": tone_amp(mono, a_start, f, lo, hi)
                       for f in (440.0, 1000.0) for lo, hi in ((0.5, 3.5), (4.2, 5.8), (6.5, 9.5))}
    res["mic_1khz_timing_drift_ms_per_block"] = drift_ms(mono)
    if video is not None:
        res.update(av_sync(media, mono, a_start))
    return res


def analyze(path):
    """Copies the input to a private temp file so external tools only ever see a path we created."""
    source = os.path.realpath(path)
    if not os.path.isfile(source) or os.path.splitext(source)[1].lower() not in (".mp4", ".mov"):
        raise ValueError("expected an existing .mp4 or .mov file")
    with tempfile.TemporaryDirectory() as work:
        media = os.path.join(work, "input" + os.path.splitext(source)[1].lower())
        shutil.copyfile(source, media)
        return analyze_media(media, os.path.basename(source))


if __name__ == "__main__":
    result = analyze(sys.argv[1])
    print(json.dumps({k: v for k, v in result.items() if k != "streams"}, indent=1))
    print(json.dumps(result["streams"]))
