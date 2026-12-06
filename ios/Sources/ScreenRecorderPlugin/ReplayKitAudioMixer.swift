import AVFoundation
import CoreMedia
import os

/// Mixes ReplayKit app audio and microphone audio into one continuous PCM stream for a single
/// AVAssetWriter audio input.
///
/// ReplayKit hands the two sources over in different formats: app audio is usually 44.1 kHz
/// big-endian Int16 delivered in large bursts, the microphone is usually 48 kHz (or 44.1 kHz)
/// little-endian Int16 mono delivered in ~1024 frame chunks. Every source is decoded according to
/// its own AudioStreamBasicDescription (endianness, sample type, layout), resampled with a
/// persistent converter so filter state survives buffer boundaries, and placed on one 48 kHz
/// timeline derived from the buffer presentation timestamps. Frames are emitted in order with
/// contiguous timestamps, so the writer never sees overlapping samples, format changes or gaps.
final class ReplayKitAudioTrackMixer {
    static let outputSampleRate: Double = 48_000
    static let outputChannels = 2

    private static let logger = Logger(subsystem: "CapgoScreenRecorder", category: "ReplayKitAudioMixer")
    private static let maxFramesPerOutputBuffer = 4_096

    /// Leading silence before the first audio sample. The writer session starts on the first
    /// video frame and trims audio before it, so this only protects early app audio bursts whose
    /// timestamps are older than the first microphone buffer.
    private let prerollFrames: Int64
    /// How far the newest source may run ahead of a silent source before audio is emitted
    /// without it. ReplayKit app audio arrives in bursts of up to ~0.5 s.
    private let maxLatencyFrames: Int64
    /// Timestamp jump treated as a real discontinuity (source paused) instead of clock jitter.
    private let resyncThresholdFrames: Int64

    private let appSource = MixerSource(name: "app")
    private let micSource = MixerSource(name: "mic")
    private var anchor: CMTime?
    private var emittedFrame: Int64 = 0
    /// Interleaved stereo Float32 frames starting at `emittedFrame`.
    private var bus: [Float] = []
    private var outputFormat: CMAudioFormatDescription?

    init(prerollSeconds: Double = 0.5, maxLatencySeconds: Double = 1.0, resyncThresholdSeconds: Double = 0.1) {
        prerollFrames = Int64(prerollSeconds * Self.outputSampleRate)
        maxLatencyFrames = Int64(maxLatencySeconds * Self.outputSampleRate)
        resyncThresholdFrames = Int64(resyncThresholdSeconds * Self.outputSampleRate)
    }

    // Satisfies SwiftLint required_deinit without custom teardown logic.
    deinit {
        // No teardown required; this deinit exists only for SwiftLint compliance.
    }

    func handleApp(_ sampleBuffer: CMSampleBuffer) -> [CMSampleBuffer] {
        ingest(sampleBuffer, into: appSource)
        return emit(flush: false)
    }

    func handleMic(_ sampleBuffer: CMSampleBuffer) -> [CMSampleBuffer] {
        ingest(sampleBuffer, into: micSource)
        return emit(flush: false)
    }

    /// Flushes everything buffered, including converter tails, as contiguous output.
    func drain() -> [CMSampleBuffer] {
        for source in [appSource, micSource] {
            if let frames = source.flushConverter() {
                place(frames, from: source)
            }
        }
        return emit(flush: true)
    }

    private func ingest(_ sampleBuffer: CMSampleBuffer, into source: MixerSource) {
        guard CMSampleBufferDataIsReady(sampleBuffer), CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }
        guard let decoded = AudioSampleDecoder.decodeStereo(sampleBuffer) else {
            Self.logger.error("Unsupported \(source.name, privacy: .public) audio format, buffer skipped")
            return
        }

        if anchor == nil {
            // Keep the anchor on the 48 kHz grid so every output timestamp is exact and contiguous.
            let start = CMTimeSubtract(pts, CMTime(value: prerollFrames, timescale: CMTimeScale(Self.outputSampleRate)))
            anchor = CMTimeConvertScale(start, timescale: CMTimeScale(Self.outputSampleRate), method: .roundHalfAwayFromZero)
        }
        let expectedFrame = frameIndex(for: pts)

        if let next = source.nextFrame {
            // A source keeps its own continuous frame counter so per-buffer rounding never adds
            // up to drift or gaps; only a real jump in timestamps re-anchors it.
            if abs(expectedFrame - next) > resyncThresholdFrames {
                source.reset()
                source.nextFrame = expectedFrame
            }
        } else {
            source.nextFrame = expectedFrame
        }

        guard let frames = source.resample(decoded.samples, sampleRate: decoded.sampleRate) else { return }
        place(frames, from: source)
    }

    private func place(_ frames: [Float], from source: MixerSource) {
        guard var start = source.nextFrame else { return }
        let frameCount = frames.count / Self.outputChannels
        source.nextFrame = start + Int64(frameCount)
        var skip = 0
        if start < emittedFrame {
            // Late data for a span already written; drop only the overlapping part.
            skip = Int(min(Int64(frameCount), emittedFrame - start))
            start = emittedFrame
        }
        let remaining = frameCount - skip
        guard remaining > 0 else { return }

        let offset = Int(start - emittedFrame) * Self.outputChannels
        let needed = offset + remaining * Self.outputChannels
        if bus.count < needed {
            bus.append(contentsOf: repeatElement(0, count: needed - bus.count))
        }
        let sourceOffset = skip * Self.outputChannels
        for index in 0..<(remaining * Self.outputChannels) {
            bus[offset + index] += frames[sourceOffset + index]
        }
    }

    private func readyFrame(flush: Bool) -> Int64 {
        let ends = [appSource.nextFrame, micSource.nextFrame].compactMap { $0 }
        guard let newest = ends.max() else { return emittedFrame }
        let busEnd = emittedFrame + Int64(bus.count / Self.outputChannels)
        if flush {
            return max(emittedFrame, busEnd)
        }
        let bothCovered = ends.count == 2 ? (ends.min() ?? emittedFrame) : emittedFrame
        let ready = max(bothCovered, newest - maxLatencyFrames)
        return min(max(emittedFrame, ready), busEnd)
    }

    private func emit(flush: Bool) -> [CMSampleBuffer] {
        guard let anchor = anchor else { return [] }
        var outputs: [CMSampleBuffer] = []
        let target = readyFrame(flush: flush)
        while emittedFrame < target {
            let count = Int(min(Int64(Self.maxFramesPerOutputBuffer), target - emittedFrame))
            let sampleCount = count * Self.outputChannels
            let chunk = bus[0..<sampleCount].map { max(-1, min(1, $0)) }
            bus.removeFirst(sampleCount)
            let pts = CMTimeAdd(anchor, CMTime(value: emittedFrame, timescale: CMTimeScale(Self.outputSampleRate)))
            emittedFrame += Int64(count)
            if let buffer = makeSampleBuffer(chunk, frameCount: count, presentationTime: pts) {
                outputs.append(buffer)
            }
        }
        return outputs
    }

    private func frameIndex(for pts: CMTime) -> Int64 {
        guard let anchor = anchor else { return 0 }
        let seconds = CMTimeGetSeconds(CMTimeSubtract(pts, anchor))
        return Int64((seconds * Self.outputSampleRate).rounded())
    }

    private func makeSampleBuffer(_ samples: [Float], frameCount: Int, presentationTime: CMTime) -> CMSampleBuffer? {
        guard let format = outputFormatDescription() else { return nil }
        let byteCount = samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == noErr, let block = blockBuffer else { return nil }
        let copyStatus = samples.withUnsafeBytes { source in
            CMBlockBufferReplaceDataBytes(
                with: source.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard copyStatus == noErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: frameCount,
            presentationTimeStamp: presentationTime,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr else { return nil }
        return sampleBuffer
    }

    private func outputFormatDescription() -> CMAudioFormatDescription? {
        if let outputFormat = outputFormat {
            return outputFormat
        }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Self.outputSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(MemoryLayout<Float>.size * Self.outputChannels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float>.size * Self.outputChannels),
            mChannelsPerFrame: UInt32(Self.outputChannels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size,
            layout: &layout,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description
        )
        guard status == noErr else { return nil }
        outputFormat = description
        return description
    }
}

/// One ReplayKit audio source with its own streaming sample rate converter.
private final class MixerSource {
    let name: String
    /// Output timeline frame where the next converted frame belongs.
    var nextFrame: Int64?
    private var converter: AVAudioConverter?
    private var converterInputRate: Double = 0

    init(name: String) {
        self.name = name
    }

    // Satisfies SwiftLint required_deinit without custom teardown logic.
    deinit {
        // No teardown required; this deinit exists only for SwiftLint compliance.
    }

    func reset() {
        converter?.reset()
    }

    /// Converts interleaved stereo Float32 at `sampleRate` to interleaved stereo Float32 at 48 kHz.
    func resample(_ samples: [Float], sampleRate: Double) -> [Float]? {
        if sampleRate == ReplayKitAudioTrackMixer.outputSampleRate {
            converter = nil
            converterInputRate = 0
            return samples
        }
        if converter == nil || converterInputRate != sampleRate {
            guard let input = Self.format(sampleRate),
                  let output = Self.format(ReplayKitAudioTrackMixer.outputSampleRate),
                  let newConverter = AVAudioConverter(from: input, to: output) else {
                return nil
            }
            newConverter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            converter = newConverter
            converterInputRate = sampleRate
        }
        guard let converter = converter,
              let inputBuffer = AudioSampleDecoder.pcmBuffer(samples, format: converter.inputFormat) else {
            return nil
        }
        return run(converter, input: inputBuffer, endOfStream: false)
    }

    /// Returns the frames still held inside the converter at end of recording.
    func flushConverter() -> [Float]? {
        guard let converter = converter else { return nil }
        let frames = run(converter, input: nil, endOfStream: true)
        self.converter = nil
        return frames
    }

    private func run(_ converter: AVAudioConverter, input: AVAudioPCMBuffer?, endOfStream: Bool) -> [Float]? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let inputFrames = Double(input?.frameLength ?? 0)
        let capacity = AVAudioFrameCount((inputFrames * ratio).rounded(.up)) + 1_024
        var supplied = input == nil
        var output: [Float] = []
        while true {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
                return nil
            }
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, outStatus in
                if supplied {
                    // .noDataNow keeps the resampler history so the next buffer continues the
                    // same waveform; .endOfStream would reset it and click on every buffer.
                    outStatus.pointee = endOfStream ? .endOfStream : .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return input
            }
            if status == .error || error != nil {
                return nil
            }
            output.append(contentsOf: AudioSampleDecoder.interleaved(buffer))
            if status != .haveData || buffer.frameLength < capacity {
                break
            }
        }
        return output
    }

    private static func format(_ sampleRate: Double) -> AVAudioFormat? {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(ReplayKitAudioTrackMixer.outputChannels),
            interleaved: false
        )
    }
}

enum AudioSampleDecoder {
    struct Decoded {
        /// Interleaved stereo Float32 in [-1, 1].
        let samples: [Float]
        let sampleRate: Double
    }

    /// Decodes linear PCM honoring the buffer's own endianness, sample type and layout, and maps
    /// it to stereo (mono is duplicated, extra channels are ignored).
    static func decodeStereo(_ sampleBuffer: CMSampleBuffer) -> Decoded? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mChannelsPerFrame > 0,
              asbd.mSampleRate > 0 else {
            return nil
        }
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard (isFloat && bits == 32) || (!isFloat && (bits == 16 || bits == 32)) else { return nil }

        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        var listSize = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &listSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        ) == noErr, listSize > 0 else {
            return nil
        }
        let rawList = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawList.deallocate() }
        let listPointer = rawList.bindMemory(to: AudioBufferList.self, capacity: 1)
        var retainedBlock: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPointer,
            bufferListSize: listSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retainedBlock
        ) == noErr else {
            return nil
        }

        let buffers = UnsafeMutableAudioBufferListPointer(listPointer)
        let channels = Int(asbd.mChannelsPerFrame)
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bigEndian = (asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        let bytesPerSample = bits / 8
        let reader = SampleReader(isFloat: isFloat, bits: bits, bigEndian: bigEndian)

        var output = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            for outChannel in 0..<2 {
                let channel = min(outChannel, channels - 1)
                let bufferIndex = nonInterleaved ? channel : 0
                guard bufferIndex < buffers.count, let data = buffers[bufferIndex].mData else { return nil }
                let stride = nonInterleaved ? 1 : channels
                let sampleIndex = frame * stride + (nonInterleaved ? 0 : channel)
                let byteOffset = sampleIndex * bytesPerSample
                guard byteOffset + bytesPerSample <= Int(buffers[bufferIndex].mDataByteSize) else { return nil }
                output[frame * 2 + outChannel] = reader.read(UnsafeRawPointer(data), byteOffset: byteOffset)
            }
        }
        return Decoded(samples: output, sampleRate: asbd.mSampleRate)
    }

    static func pcmBuffer(_ interleavedStereo: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = interleavedStereo.count / 2
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let channelData = buffer.floatChannelData else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            channelData[0][frame] = interleavedStereo[frame * 2]
            channelData[1][frame] = interleavedStereo[frame * 2 + 1]
        }
        return buffer
    }

    static func interleaved(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let channelData = buffer.floatChannelData else { return [] }
        var output = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            output[frame * 2] = channelData[0][frame]
            output[frame * 2 + 1] = channelData[1][frame]
        }
        return output
    }
}

private struct SampleReader {
    let isFloat: Bool
    let bits: Int
    let bigEndian: Bool

    func read(_ base: UnsafeRawPointer, byteOffset: Int) -> Float {
        if bits == 16 {
            let raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt16.self)
            let value = bigEndian ? UInt16(bigEndian: raw) : UInt16(littleEndian: raw)
            return Float(Int16(bitPattern: value)) / 32_768
        }
        let raw = base.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self)
        let value = bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw)
        if isFloat {
            return Float(bitPattern: value)
        }
        return Float(Int32(bitPattern: value)) / 2_147_483_648
    }
}
