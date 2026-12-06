# iOS recordAudio evidence (Refs #264)

These files back the iOS `recordAudio: true` audio fix. They are not shipped in the npm package.

## What the harness does

`harness/main.swift` is a macOS command line tool that feeds ReplayKit shaped buffers, in real time,
through `ReplayKitAudioTrackMixer` and an `AVAssetWriter` configured like `Wyler.swift`
(H.264 video, AAC 48 kHz stereo 128 kbps audio, `expectsMediaDataInRealTime`):

- app audio: 44.1 kHz stereo Int16 big-endian (flags 0xE, the format ReplayKit uses for
  `.audioApp`), 440 Hz at 0.25, delivered in 0.25 s bursts 0.25 s late, plus a 20 ms 2 kHz beep at
  2 s, 5 s and 8 s. No app buffers at all between 4 s and 6 s (app silent).
- microphone: 48 kHz mono Int16 little-endian, 1 kHz at 0.25, 1024 frame chunks, +-0.2 ms
  timestamp jitter.
- video: 30 fps, a white frame at 2 s, 5 s and 8 s (A/V sync markers).

`main-before.mp4` was produced with the mixer and writer logic from `main` (b4f66cf),
`fix-after.mp4` with this branch. `harness/analyze.py` produced the `*.analysis.json` files
(ffprobe, 20 ms sinusoid fit SNR, sample jump clicks, tone amplitudes, 1 kHz phase drift,
beep vs flash offset).

Build and run (macOS 27.0.1, Xcode 27.2, Apple M4):

```bash
swiftc -O -o h_before harness/main.swift <main ReplayKitAudioMixer.swift>
swiftc -O -o h_after harness/main.swift ios/Sources/ScreenRecorderPlugin/ReplayKitAudioMixer.swift
./h_before main-before.mp4 drop
./h_after fix-after.mp4 queue
python3 harness/analyze.py fix-after.mp4
```

## Results

| metric | main | fix |
| --- | --- | --- |
| audio duration vs video | 13.15 s vs 9.90 s | 9.91 s vs 9.93 s |
| clipped samples | 25710 | 0 |
| 20 ms windows with SNR below 20 dB | 294 of 628 | 1 of 465 |
| SNR median / 5th percentile | 39.0 / -32.8 dB | 52.7 / 40.2 dB |
| sample jumps above a clean signal (clicks) | 178579 | 0 |
| 440 Hz app tone amplitude (expected 0.25) | 0.044 to 0.059 | 0.250 |
| 1 kHz mic tone amplitude (expected 0.25) | 0.0003 to 0.0011 | 0.249 to 0.250 |
| mic tone while app is silent (4 s to 6 s) | 0.0011 | 0.2498 |
| 1 kHz timing drift over the file | not measurable (tone destroyed) | 0.000 ms |
| beep vs white frame offset | beeps not detectable (noise) | +0.1 ms, +0.1 ms |

This is a synthetic, simulator free reproduction. It is not a real device recording.

## Android emulator

Android 15 (API 35) emulator, `sdk_gphone64_arm64` (Pixel 6 profile), on mac20. The example app
was built from this branch with a local-only "AUTO TEST" button (not committed) that plays a WebAudio
tone and calls `start({ recordAudio: true })`, waits 12 s, then calls `stop()`.

- `android/main-crash-logcat.txt`: with `main`, `start({ recordAudio: true })` crashes the app on
  Android 14+. `startForeground` asks for the microphone service type, but no manifest declares
  `FOREGROUND_SERVICE_MICROPHONE`.
- `android/main-audio-settings-8khz.mp4`: crash fixed, `main` audio settings. MediaRecorder falls
  back to AAC 8000 Hz mono at 12.3 kbps.
- `android/fix-44khz.mp4`: this branch. AAC 44100 Hz mono at 96 kbps, audio 12.00 s, video
  10.88 s (the emulator only encodes a frame when the screen changes, so the last video frame comes
  early). No silent gaps over 100 ms, 0 clipped samples, 0 click samples.

Android records only the microphone, not app audio. The emulator mic is the host's virtual input
on a cloud Mac mini with no microphone, so a real device is still needed to judge how clean it sounds.
