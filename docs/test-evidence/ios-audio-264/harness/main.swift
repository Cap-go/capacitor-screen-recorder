// Offline reproduction harness for the ReplayKit recordAudio path.
// Feeds ReplayKit-shaped buffers (app: 44.1 kHz stereo big-endian Int16 in 0.25 s bursts,
// mic: 48 kHz mono little-endian Int16 in 1024-frame chunks) in real time through
// ReplayKitAudioTrackMixer and an AVAssetWriter configured like Wyler.swift, then writes an mp4.
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

let args = CommandLine.arguments
let outPath = args[1]
let pendingQueue = args.count > 2 && args[2] == "queue"   // new writer behavior
let duration = 10.0
let base = 1000.0 // host clock seconds at t=0

func cm(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 1_000_000_000) }

func pcmBuffer(rate: Double, channels: Int, bigEndian: Bool, frames: Int, pts: Double, gen: (Int) -> Double) -> CMSampleBuffer {
    var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | (bigEndian ? kAudioFormatFlagIsBigEndian : 0),
        mBytesPerPacket: UInt32(2 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(2 * channels),
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
    var fmt: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &fmt)
    var data = [UInt16](repeating: 0, count: frames * channels)
    for i in 0..<frames {
        let v = Int16(max(-32768, min(32767, (gen(i) * 32767).rounded())))
        let raw = UInt16(bitPattern: v)
        for c in 0..<channels { data[i * channels + c] = bigEndian ? raw.bigEndian : raw.littleEndian }
    }
    let bytes = data.count * 2
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
    var sb: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: fmt!, sampleCount: frames, presentationTimeStamp: cm(pts), packetDescriptions: nil, sampleBufferOut: &sb)
    return sb!
}

func videoBuffer(pts: Double, white: Bool) -> CMSampleBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    memset(CVPixelBufferGetBaseAddress(pb!), white ? 255 : 16, CVPixelBufferGetDataSize(pb!))
    CVPixelBufferUnlockBaseAddress(pb!, [])
    var fmt: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb!, formatDescriptionOut: &fmt)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: cm(pts), decodeTimeStamp: .invalid)
    var sb: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb!, formatDescription: fmt!, sampleTiming: &timing, sampleBufferOut: &sb)
    return sb!
}

enum Kind { case video, app, mic }
struct Event { let deliver: Double; let kind: Kind; let make: () -> CMSampleBuffer }
var events: [Event] = []
// Video 30 fps starting at 0.1 s; white flash frames at 2.0, 5.0, 8.0 s for A/V sync checks.
var t = 0.1
while t < duration {
    let tt = t
    let white = [2.0, 5.0, 8.0].contains { abs(tt - $0) < 0.017 }
    events.append(Event(deliver: tt + 0.005, kind: .video) { videoBuffer(pts: base + tt, white: white) })
    t += 1.0 / 30.0
}
func appSample(_ ts: Double) -> Double {
    let beepStarts = [2.0, 5.0, 8.0]
    let inBeep = beepStarts.contains { ts >= $0 && ts < $0 + 0.02 }
    let beep = inBeep ? 0.25 * sin(2 * .pi * 2000 * ts) : 0
    return 0.25 * sin(2 * .pi * 440 * ts) + beep
}

func makeAppBurst(start: Int) -> CMSampleBuffer {
    pcmBuffer(rate: 44_100, channels: 2, bigEndian: true, frames: 11_025, pts: base + Double(start) / 44_100) { i in
        appSample(Double(start + i) / 44_100)
    }
}

func makeMicChunk(start: Int, jitter: Double) -> CMSampleBuffer {
    pcmBuffer(rate: 48_000, channels: 1, bigEndian: false, frames: 1024, pts: base + Double(start) / 48_000 + jitter) { i in
        0.25 * sin(2 * .pi * 1000 * Double(start + i) / 48_000)
    }
}

// App audio: 440 Hz, amp 0.25, 44.1 kHz stereo BE, bursts of 11025 frames delivered 0.25 s late.
// A 20 ms 2 kHz beep at 2.0/5.0/8.0 s marks A/V sync. No buffers at all during [4, 6) (app silent).
let appRate = 44_100.0
var f = 0
while Double(f) / appRate < duration {
    let start = f
    let startS = Double(start) / appRate
    if !(startS >= 4.0 && startS < 6.0) {
        events.append(Event(deliver: startS + 0.25 + 0.25, kind: .app) { makeAppBurst(start: start) })
    }
    f += 11_025
}
// Mic: 1 kHz, amp 0.25, 48 kHz mono LE, 1024-frame chunks, +-0.2 ms timestamp jitter.
let micRate = 48_000.0
f = 0
var rng = SystemRandomNumberGenerator()
while Double(f) / micRate < duration {
    let start = f
    let startS = Double(start) / micRate
    let jitter = Double.random(in: -0.0002...0.0002, using: &rng)
    events.append(Event(deliver: startS + 1024 / micRate + 0.002, kind: .mic) { makeMicChunk(start: start, jitter: jitter) })
    f += 1024
}
events.sort { $0.deliver < $1.deliver }

let url = URL(fileURLWithPath: outPath)
try? FileManager.default.removeItem(at: url)
let writer: AVAssetWriter
do {
    writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
} catch {
    print("cannot create writer: \(error)")
    exit(1)
}
let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
vIn.expectsMediaDataInRealTime = true
writer.add(vIn)
let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
aIn.expectsMediaDataInRealTime = true
writer.add(aIn)
let mixer = ReplayKitAudioTrackMixer()
var pending: [CMSampleBuffer] = []
var dropped = 0
var appended = 0
var appendFailed = 0
func push(_ samples: [CMSampleBuffer], finishing: Bool = false) {
    if !pendingQueue {
        // main behavior: drop unless writing and ready
        for s in samples {
            if writer.status == .writing && aIn.isReadyForMoreMediaData { if aIn.append(s) { appended += 1 } else { appendFailed += 1 } } else { dropped += 1 }
        }
        return
    }
    pending.append(contentsOf: samples)
    var waited = 0
    while let s = pending.first, writer.status == .writing {
        if !aIn.isReadyForMoreMediaData { guard finishing, waited < 100 else { return }; waited += 1; usleep(5000); continue }
        pending.removeFirst()
        if aIn.append(s) { appended += 1 } else { appendFailed += 1 }
    }
}
let wall = Date()
for e in events {
    let wait = e.deliver - Date().timeIntervalSince(wall)
    if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
    let sb = e.make()
    switch e.kind {
    case .video:
        let starting = writer.status == .unknown
        if starting { writer.startWriting(); writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sb)) }
        // main skips the frame that starts the session; the fix appends it.
        if pendingQueue || !starting, writer.status == .writing, vIn.isReadyForMoreMediaData { vIn.append(sb) }
    case .app: push(mixer.handleApp(sb))
    case .mic: push(mixer.handleMic(sb))
    }
}
push(mixer.drain(), finishing: true)
vIn.markAsFinished(); aIn.markAsFinished()
let sem = DispatchSemaphore(value: 0)
writer.finishWriting { sem.signal() }
sem.wait()
print("status=\(writer.status.rawValue) error=\(String(describing: writer.error)) appended=\(appended) dropped=\(dropped) appendFailed=\(appendFailed) pendingLeft=\(pending.count)")
