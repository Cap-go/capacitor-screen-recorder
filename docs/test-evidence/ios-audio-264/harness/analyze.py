#!/usr/bin/env python3
"""A/V analysis for screen recorder test files. Usage: analyze.py file.mp4 [--tones 440,1000,2000] [--json out]"""
import json, subprocess, sys
import numpy as np

def probe(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
        "stream=index,codec_type,codec_name,sample_rate,channels,start_time,duration,nb_frames,r_frame_rate,width,height",
        "-of", "json", path], capture_output=True, text=True, check=True).stdout
    return json.loads(out)["streams"]

def decode_audio(path):
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-map", "0:a:0", "-f", "f32le", "-ac", "2", "-ar", "48000", "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32).reshape(-1, 2)

def flash_times(path):
    out = subprocess.run(["ffmpeg", "-v", "info", "-i", path, "-map", "0:v:0", "-vf", "signalstats,metadata=print:key=lavfi.signalstats.YAVG", "-f", "null", "-"],
                         capture_output=True, text=True).stderr
    times, vals, t = [], [], None
    for line in out.splitlines():
        if "pts_time:" in line:
            t = float(line.split("pts_time:")[1].split()[0])
        elif "YAVG=" in line and t is not None:
            times.append(t); vals.append(float(line.split("YAVG=")[1]))
    times, vals = np.array(times), np.array(vals)
    hits = times[vals > 128] if len(vals) else np.array([])
    groups = []
    for h in hits:
        if not groups or h - groups[-1][-1] > 0.2: groups.append([h])
        else: groups[-1].append(h)
    return [g[0] for g in groups]

def analyze(path, tones=(440.0, 1000.0, 2000.0)):
    streams = probe(path)
    a = next((s for s in streams if s["codec_type"] == "audio"), None)
    v = next((s for s in streams if s["codec_type"] == "video"), None)
    res = {"file": path, "streams": streams}
    if a is None:
        res["error"] = "no audio stream"; return res
    x = decode_audio(path)
    sr = 48000
    a_start = float(a.get("start_time", 0) or 0)
    mono = x.mean(axis=1)
    res["audio_seconds_decoded"] = len(mono) / sr
    res["audio_duration"] = float(a.get("duration", 0) or 0)
    if v: res["video_duration"] = float(v.get("duration", 0) or 0); res["video_start"] = float(v.get("start_time", 0) or 0)
    res["audio_start"] = a_start
    res["peak"] = float(np.abs(x).max())
    res["clipped_samples"] = int((np.abs(x) >= 0.999).sum())
    # windowed sinusoid fit
    win = int(0.02 * sr)
    n = len(mono) // win
    tt = np.arange(win) / sr
    snrs, rmss, starts = [], [], []
    for i in range(n):
        seg = mono[i*win:(i+1)*win].astype(np.float64)
        t0 = i * win / sr
        cols = [np.ones(win)]
        for f in tones:
            cols += [np.sin(2*np.pi*f*(tt+t0)), np.cos(2*np.pi*f*(tt+t0))]
        A = np.stack(cols, 1)
        coef, *_ = np.linalg.lstsq(A, seg, rcond=None)
        resid = seg - A @ coef
        sig = np.sqrt(np.mean((A @ coef) ** 2)) + 1e-12
        rn = np.sqrt(np.mean(resid ** 2)) + 1e-12
        snrs.append(20*np.log10(sig/rn)); rmss.append(np.sqrt(np.mean(seg**2))); starts.append(t0 + a_start)
    snrs, rmss, starts = np.array(snrs), np.array(rmss), np.array(starts)
    # ignore first/last 0.3 s (encoder priming, stop edge)
    m = (starts > a_start + 0.3) & (starts < a_start + len(mono)/sr - 0.3)
    s_m, r_m = snrs[m], rmss[m]
    res["windows_20ms"] = int(m.sum())
    res["snr_db_median"] = round(float(np.median(s_m)), 1)
    res["snr_db_p5"] = round(float(np.percentile(s_m, 5)), 1)
    res["windows_snr_below_20db"] = int((s_m < 20).sum())
    res["windows_silent_rms_below_0.01"] = int((r_m < 0.01).sum())
    # clicks: sample-to-sample jumps larger than any clean tone mix can produce
    d1 = np.abs(np.diff(mono))
    clean_max = sum(0.25 * 2*np.pi*f/sr for f in tones) * 1.5
    res["click_samples_d1_over_clean_max"] = int((d1 > max(clean_max, 0.05)).sum())
    # tone amplitude per segment
    def amp(f, lo, hi):
        i0, i1 = int((lo - a_start)*sr), int((hi - a_start)*sr)
        seg = mono[max(i0,0):max(i1,0)].astype(np.float64)
        if len(seg) < sr//10: return None
        t = (np.arange(len(seg)) + max(i0,0)) / sr
        A = np.stack([np.sin(2*np.pi*f*t), np.cos(2*np.pi*f*t)], 1)
        c, *_ = np.linalg.lstsq(A, seg, rcond=None)
        return round(float(np.hypot(*c)), 4)
    res["tone_amp"] = {f"{int(f)}Hz@{lo}-{hi}s": amp(f, lo, hi) for f in (440.0, 1000.0) for lo, hi in ((0.5, 3.5), (4.2, 5.8), (6.5, 9.5))}
    # drift: 1 kHz phase per 1 s block, converted to ms timing offset relative to first block
    offs = []
    for k in range(int(len(mono)/sr)):
        seg = mono[k*sr:(k+1)*sr].astype(np.float64); t = (np.arange(sr) + k*sr) / sr
        A = np.stack([np.sin(2*np.pi*1000*t), np.cos(2*np.pi*1000*t)], 1)
        c, *_ = np.linalg.lstsq(A, seg, rcond=None)
        offs.append(np.arctan2(c[1], c[0]))
    if len(offs) > 2:
        ph = np.unwrap(np.array(offs)); ms = (ph - ph[0]) / (2*np.pi*1000) * 1000
        res["mic_1khz_timing_drift_ms_per_block"] = [round(float(z), 3) for z in ms]
    # A/V sync: 2 kHz beep onsets vs white flash frames
    if v is not None:
        fl = flash_times(path)
        bp_t = np.arange(len(mono)) / sr
        b = mono * np.sin(2*np.pi*2000*bp_t); c = mono * np.cos(2*np.pi*2000*bp_t)
        k = int(0.002 * sr); ker = np.ones(k)/k
        env = 2*np.sqrt(np.convolve(b, ker, 'same')**2 + np.convolve(c, ker, 'same')**2)
        beeps, last = [], -1
        for i in np.where(env > 0.12)[0]:
            if i - last > sr*0.5: beeps.append(i/sr + a_start)
            last = i
        res["flash_times_s"] = [round(z, 3) for z in fl]
        res["beep_times_s"] = [round(z, 3) for z in beeps]
        pairs = [(bt - ft) for ft in fl for bt in beeps if abs(bt - ft) < 0.5]
        res["av_offset_ms_audio_minus_video"] = [round(p*1000, 1) for p in pairs]
    return res

if __name__ == "__main__":
    r = analyze(sys.argv[1])
    print(json.dumps({k: v for k, v in r.items() if k != "streams"}, indent=1))
    print(json.dumps(r["streams"]))
