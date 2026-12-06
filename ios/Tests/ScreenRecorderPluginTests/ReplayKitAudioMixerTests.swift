import AVFoundation
import CoreMedia
import XCTest
@testable import ScreenRecorderPlugin

final class ReplayKitAudioMixerTests: XCTestCase {
    private let base = 1_000.0

    func testBigEndianAppAudioIsDecodedNotTreatedAsNative() throws {
        let app = makePCM(rate: 44_100, channels: 2, bigEndian: true, frames: 441, startSeconds: 0) { _ in 0.25 }
        let decoded = try XCTUnwrap(AudioSampleDecoder.decodeStereo(app))
        XCTAssertEqual(decoded.sampleRate, 44_100)
        XCTAssertEqual(decoded.samples.count, 441 * 2)
        for sample in decoded.samples {
            XCTAssertEqual(sample, 0.25, accuracy: 0.001)
        }
    }

    func testMixedOutputIsContiguousSingleFormatAndKeepsBothSources() throws {
        let mixer = ReplayKitAudioTrackMixer()
        var outputs: [CMSampleBuffer] = []
        var appFrame = 0
        var micFrame = 0
        // 3 s of audio: app in 0.25 s bursts (44.1 kHz stereo big-endian), mic in 1024-frame chunks.
        while Double(micFrame) / 48_000 < 3 {
            let micStart = micFrame
            outputs += mixer.handleMic(makePCM(rate: 48_000, channels: 1, bigEndian: false, frames: 1_024,
                                               startSeconds: Double(micStart) / 48_000) { index in
                0.25 * sin(2 * .pi * 1_000 * Double(micStart + index) / 48_000)
            })
            micFrame += 1_024
            while Double(appFrame + 11_025) / 44_100 <= Double(micFrame) / 48_000 {
                let appStart = appFrame
                outputs += mixer.handleApp(makePCM(rate: 44_100, channels: 2, bigEndian: true, frames: 11_025,
                                                   startSeconds: Double(appStart) / 44_100) { index in
                    0.25 * sin(2 * .pi * 440 * Double(appStart + index) / 44_100)
                })
                appFrame += 11_025
            }
        }
        outputs += mixer.drain()
        XCTAssertFalse(outputs.isEmpty)

        var expectedStart: CMTime?
        var samples: [Float] = []
        for buffer in outputs {
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(buffer))
            let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
            XCTAssertEqual(asbd.mSampleRate, 48_000)
            XCTAssertEqual(asbd.mChannelsPerFrame, 2)
            XCTAssertNotEqual(asbd.mFormatFlags & kAudioFormatFlagIsFloat, 0)
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
            if let expected = expectedStart {
                XCTAssertEqual(CMTimeCompare(pts, expected), 0, "output timestamps must be contiguous")
            }
            let frames = CMTime(value: CMTimeValue(CMSampleBufferGetNumSamples(buffer)), timescale: 48_000)
            expectedStart = CMTimeAdd(pts, frames)
            samples += try XCTUnwrap(AudioSampleDecoder.decodeStereo(buffer)).samples
        }

        // Window 1 s to 2 s after the first source sample (output starts with a 0.5 s preroll).
        let first = CMSampleBufferGetPresentationTimeStamp(try XCTUnwrap(outputs.first))
        let origin = Int(((base - CMTimeGetSeconds(first)) * 48_000).rounded())
        let left = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        let window = Array(left[(origin + 48_000)..<(origin + 96_000)])
        XCTAssertEqual(toneAmplitude(window, frequency: 1_000, firstFrame: 48_000), 0.25, accuracy: 0.01)
        XCTAssertEqual(toneAmplitude(window, frequency: 440, firstFrame: 48_000), 0.25, accuracy: 0.01)
        XCTAssertLessThan(window.map { abs($0) }.max() ?? 1, 0.55)
    }

    func testMicKeepsFlowingWhenAppAudioStops() {
        let mixer = ReplayKitAudioTrackMixer()
        var outputs: [CMSampleBuffer] = []
        outputs += mixer.handleApp(makePCM(rate: 44_100, channels: 2, bigEndian: true, frames: 4_410, startSeconds: 0) { _ in 0 })
        var micFrame = 0
        while Double(micFrame) / 48_000 < 3 {
            outputs += mixer.handleMic(makePCM(rate: 48_000, channels: 1, bigEndian: false, frames: 1_024,
                                               startSeconds: Double(micFrame) / 48_000) { _ in 0.1 })
            micFrame += 1_024
        }
        let emittedWhileRecording = outputs.reduce(0) { $0 + CMSampleBufferGetNumSamples($1) }
        // Only the latency window may be held back while app audio is missing.
        XCTAssertGreaterThan(emittedWhileRecording, 48_000)
        outputs += mixer.drain()
        let total = outputs.reduce(0) { $0 + CMSampleBufferGetNumSamples($1) }
        XCTAssertGreaterThanOrEqual(total, 3 * 48_000)
    }

    private func toneAmplitude(_ window: [Float], frequency: Double, firstFrame: Int) -> Double {
        var sinSum = 0.0
        var cosSum = 0.0
        for (index, value) in window.enumerated() {
            let phase = 2 * .pi * frequency * Double(firstFrame + index) / 48_000
            sinSum += Double(value) * sin(phase)
            cosSum += Double(value) * cos(phase)
        }
        return 2 * hypot(sinSum, cosSum) / Double(window.count)
    }

    private func makePCM(rate: Double, channels: Int, bigEndian: Bool, frames: Int, startSeconds: Double,
                         generator: (Int) -> Double) -> CMSampleBuffer {
        let endianFlag = bigEndian ? kAudioFormatFlagIsBigEndian : 0
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | endianFlag,
            mBytesPerPacket: UInt32(2 * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(2 * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        var data = [UInt16](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = UInt16(bitPattern: Int16(max(-32_768, min(32_767, (generator(frame) * 32_767).rounded()))))
            for channel in 0..<channels {
                data[frame * channels + channel] = bigEndian ? value.bigEndian : value.littleEndian
            }
        }
        let byteCount = data.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        data.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0,
                                              dataLength: byteCount)
        }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: block!,
            formatDescription: format!,
            sampleCount: frames,
            presentationTimeStamp: CMTime(seconds: base + startSeconds, preferredTimescale: 1_000_000_000),
            packetDescriptions: nil,
            sampleBufferOut: &buffer
        )
        return buffer!
    }
}
