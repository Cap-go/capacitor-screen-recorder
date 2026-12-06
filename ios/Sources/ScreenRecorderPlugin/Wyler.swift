//
//  ScreenRecorder.swift
//  Wyler
//
//  Created by Cesar Vargas on 10.04.20.
//  Copyright © 2020 Cesar Vargas. All rights reserved.
//

import AVFoundation
import Foundation
import Photos
import ReplayKit
import UIKit

public enum ScreenRecorderError: Error {
    case notAvailable
    case photoLibraryAccessNotGranted
    case alreadyRecording
}

public enum VideoContainerFormat {
    case mp4
    case mov

    var fileType: AVFileType {
        switch self {
        case .mp4:
            return .mp4
        case .mov:
            return .mov
        }
    }

    var fileExtension: String {
        switch self {
        case .mp4:
            return "mp4"
        case .mov:
            return "mov"
        }
    }

    static func from(_ value: String?) -> VideoContainerFormat {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mov", "video/quicktime", "quicktime":
            return .mov
        default:
            return .mp4
        }
    }
}

public final class ScreenRecorder: NSObject, RPScreenRecorderDelegate {
    private var videoOutputURL: URL?
    private var didCreateOutputFile = false
    private var videoWriter: AVAssetWriter?
    private var videoWriterInput: AVAssetWriterInput?
    private var audioWriterInput: AVAssetWriterInput?
    private var audioTrackMixer: ReplayKitAudioTrackMixer?
    private let audioMixerQueue = DispatchQueue(label: "CapgoScreenRecorder.audioMixer")
    /// Mixed audio waiting for the writer (before the session starts or while the input is busy).
    /// Only touched on `audioMixerQueue`.
    private var pendingAudioSamples: [CMSampleBuffer] = []
    private let maxPendingAudioSamples = 256
    private var saveToCameraRoll = false
    private var recordAudio = false
    private var videoFormat: VideoContainerFormat = .mp4
    private var isRecording = false
    private var stopRequested = false
    private var startSettled = false
    private var videoHasContent = false
    private var isFinalizingExternally = false
    private var pendingStartHandler: ((Error?) -> Void)?
    private let stateLock = NSLock()
    /// Fired when recording ends without `stoprecording()` being called.
    public var onExternalStop: ((URL?, Error?) -> Void)?
    /// When true, the local file at stop is left on disk so the caller can read it from the returned URL.
    public var preserveOutputFileForCaller = false
    let recorder = RPScreenRecorder.shared()

    public func startRecording(to outputURL: URL? = nil,
                               size: CGSize? = nil,
                               saveToCameraRoll: Bool = false,
                               recordAudio: Bool = false,
                               videoFormat: VideoContainerFormat = .mp4,
                               handler: @escaping (Error?) -> Void) {
        guard !isRecording, !isFinalizingExternally else {
            return handler(ScreenRecorderError.alreadyRecording)
        }
        isRecording = true
        pendingStartHandler = nil
        stopRequested = false
        startSettled = false
        videoHasContent = false
        isFinalizingExternally = false
        recorder.delegate = self

        self.saveToCameraRoll = saveToCameraRoll
        self.recordAudio = recordAudio
        self.videoFormat = videoFormat
        resetWriterState()

        recorder.isMicrophoneEnabled = recordAudio

        var attemptOutputURL: URL?
        var attemptDidCreate = false

        do {
            if recordAudio {
                try configureAudioSession()
            }
            try createVideoWriter(in: outputURL)
            attemptOutputURL = self.videoOutputURL
            attemptDidCreate = self.didCreateOutputFile
            addVideoWriterInput(size: size)
            if recordAudio {
                self.audioWriterInput = createAndAddAudioInput()
                self.audioTrackMixer = ReplayKitAudioTrackMixer()
            }
            startCapture(handler: handler)
        } catch let err {
            isRecording = false
            if let cleanupURL = attemptOutputURL {
                self.deleteOutputFileIfNeeded(outputURL: cleanupURL, didCreate: attemptDidCreate)
            } else if self.didCreateOutputFile, let cleanupURL = self.videoOutputURL {
                self.deleteOutputFileIfNeeded(outputURL: cleanupURL, didCreate: true)
            }
            handler(err)
        }
    }

    private func resetWriterState() {
        videoWriter = nil
        videoWriterInput = nil
        audioWriterInput = nil
        audioTrackMixer = nil
        audioMixerQueue.sync { pendingAudioSamples.removeAll() }
        videoOutputURL = nil
        didCreateOutputFile = false
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .mixWithOthers])
        try session.setActive(true)
    }

    private func createVideoWriter(in outputURL: URL? = nil) throws {
        let newVideoOutputURL: URL

        if let passedVideoOutput = outputURL {
            self.didCreateOutputFile = false
            self.videoOutputURL = passedVideoOutput
            newVideoOutputURL = passedVideoOutput
        } else {
            let documentsPath = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0] as NSString
            let fileName = "WylerNewVideo-\(UUID().uuidString).\(videoFormat.fileExtension)"
            newVideoOutputURL = URL(fileURLWithPath: documentsPath.appendingPathComponent(fileName))
            self.didCreateOutputFile = true
            self.videoOutputURL = newVideoOutputURL
        }

        do {
            try FileManager.default.removeItem(at: newVideoOutputURL)
        } catch {}

        do {
            try videoWriter = AVAssetWriter(outputURL: newVideoOutputURL, fileType: videoFormat.fileType)
        } catch let writerError as NSError {
            videoWriter = nil
            throw writerError
        }
    }

    private func addVideoWriterInput(size: CGSize?) {
        let pixelSize = resolvedVideoPixelSize(explicit: size)

        let videoSettings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264,
                                            AVVideoWidthKey: pixelSize.width,
                                            AVVideoHeightKey: pixelSize.height]

        let newVideoWriterInput = AVAssetWriterInput(mediaType: AVMediaType.video, outputSettings: videoSettings)
        self.videoWriterInput = newVideoWriterInput
        newVideoWriterInput.expectsMediaDataInRealTime = true
        videoWriter?.add(newVideoWriterInput)
    }

    func resolvedVideoPixelSize(explicit size: CGSize?) -> CGSize {
        if let size = size {
            return evenPixelSize(from: size)
        }
        var bounds = CGRect.zero
        var scale: CGFloat = 1
        let readScreen: () -> Void = {
            bounds = UIScreen.main.bounds
            scale = UIScreen.main.scale
        }
        if Thread.isMainThread {
            readScreen()
        } else {
            DispatchQueue.main.sync(execute: readScreen)
        }
        let pixelSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return evenPixelSize(from: pixelSize)
    }

    func evenPixelSize(from size: CGSize) -> CGSize {
        func even(_ value: CGFloat) -> Int {
            let rounded = Int(value.rounded())
            return max(2, (rounded / 2) * 2)
        }
        return CGSize(width: CGFloat(even(size.width)), height: CGFloat(even(size.height)))
    }

    private func createAndAddAudioInput() -> AVAssetWriterInput? {
        let audioInput: AVAssetWriterInput
        switch videoFormat {
        case .mp4:
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ]
            audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        case .mov:
            audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
        }
        audioInput.expectsMediaDataInRealTime = true
        guard let writer = videoWriter, writer.canAdd(audioInput) else {
            return nil
        }
        writer.add(audioInput)
        return audioInput
    }

    private func startCapture(handler: @escaping (Error?) -> Void) {
        let outputURL = self.videoOutputURL
        let didCreate = self.didCreateOutputFile

        guard recorder.isAvailable else {
            self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
            self.isRecording = false
            return handler(ScreenRecorderError.notAvailable)
        }
        pendingStartHandler = handler
        var sent = false
        recorder.startCapture(handler: { (sampleBuffer, sampleType, passedError) in
            if let passedError = passedError {
                if !sent {
                    self.failPendingStart(passedError, outputURL: outputURL, didCreate: didCreate)
                    sent = true
                } else if self.isRecording && !self.stopRequested && !self.isFinalizingExternally {
                    self.handleRecordingEndedExternally(error: passedError)
                }
                return
            }

            switch sampleType {
            case .video:
                self.handleSampleBuffer(sampleBuffer: sampleBuffer)
            case .audioApp:
                if self.recordAudio, let mixer = self.audioTrackMixer {
                    self.audioMixerQueue.sync {
                        self.enqueueAudio(mixer.handleApp(sampleBuffer))
                    }
                }
            case .audioMic:
                if self.recordAudio, let mixer = self.audioTrackMixer {
                    self.audioMixerQueue.sync {
                        self.enqueueAudio(mixer.handleMic(sampleBuffer))
                    }
                }
            default:
                break
            }
            if !sent {
                self.completePendingStart(nil)
                sent = true
            }
        })
    }

    private func completePendingStart(_ error: Error?) {
        stateLock.lock()
        let startHandler = pendingStartHandler
        pendingStartHandler = nil
        startSettled = true
        if error != nil {
            isRecording = false
        }
        stateLock.unlock()
        startHandler?(error)
    }

    private func failPendingStart(_ error: Error, outputURL: URL?, didCreate: Bool) {
        recorder.delegate = nil
        videoWriterInput?.markAsFinished()
        audioWriterInput?.markAsFinished()
        if videoWriter?.status == .writing {
            videoWriter?.cancelWriting()
        }
        deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
        completePendingStart(error)
    }

    private func handleSampleBuffer(sampleBuffer: CMSampleBuffer) {
        if self.videoWriter?.status == AVAssetWriter.Status.unknown {
            self.videoWriter?.startWriting()
            self.videoWriter?.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        }
        // Append the frame that started the session too, so video and audio start together.
        if self.videoWriter?.status == AVAssetWriter.Status.writing &&
            self.videoWriterInput?.isReadyForMoreMediaData == true {
            self.videoWriterInput?.append(sampleBuffer)
            self.videoHasContent = true
        }
    }

    /// Queues mixed audio and hands it to the writer in order. Samples are never dropped just
    /// because the session has not started yet or the input is momentarily busy; dropping them
    /// is what produced audible gaps. Must run on `audioMixerQueue`.
    private func enqueueAudio(_ samples: [CMSampleBuffer], finishing: Bool = false) {
        pendingAudioSamples.append(contentsOf: samples)
        if pendingAudioSamples.count > maxPendingAudioSamples {
            pendingAudioSamples.removeFirst(pendingAudioSamples.count - maxPendingAudioSamples)
        }
        guard let writerInput = audioWriterInput, let writer = videoWriter else { return }
        var waitedForInput = 0
        while let sample = pendingAudioSamples.first, writer.status == .writing {
            if !writerInput.isReadyForMoreMediaData {
                // While recording, retry on the next callback. When finishing, give the
                // encoder a short moment instead of losing the tail.
                guard finishing, waitedForInput < 100 else { return }
                waitedForInput += 1
                usleep(5_000)
                continue
            }
            pendingAudioSamples.removeFirst()
            writerInput.append(sample)
        }
    }

    public func stoprecording(handler: @escaping (Error?, URL?) -> Void) {
        if isFinalizingExternally || !isRecording {
            handler(nil, nil)
            return
        }
        stopRequested = true
        recorder.delegate = nil
        recorder.stopCapture(handler: { error in
            let outputURL = self.videoOutputURL
            let didCreate = self.didCreateOutputFile
            let shouldSaveToCameraRoll = self.saveToCameraRoll
            let complete: (Error?, URL?) -> Void = { stopError, output in
                self.isRecording = false
                handler(stopError, output)
            }

            if let error = error {
                self.videoWriterInput?.markAsFinished()
                self.audioWriterInput?.markAsFinished()
                if self.videoWriter?.status == .writing {
                    self.videoWriter?.cancelWriting()
                }
                self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                complete(error, nil)
                return
            }

            self.audioMixerQueue.sync {
                if let mixer = self.audioTrackMixer {
                    self.enqueueAudio(mixer.drain(), finishing: true)
                }
            }

            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()

            guard let writer = self.videoWriter else {
                complete(nil, outputURL)
                return
            }

            if writer.status == .writing {
                writer.finishWriting {
                    if let finishError = writer.error {
                        self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                        complete(finishError, nil)
                        return
                    }
                    if shouldSaveToCameraRoll {
                        self.saveVideoToCameraRollAfterAuthorized(outputURL: outputURL,
                                                                    didCreate: didCreate,
                                                                    handler: complete)
                    } else {
                        complete(nil, outputURL)
                        if !self.preserveOutputFileForCaller {
                            self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                        }
                    }
                }
            } else if writer.status == .failed {
                self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                complete(writer.error, nil)
            } else {
                if shouldSaveToCameraRoll {
                    self.saveVideoToCameraRollAfterAuthorized(outputURL: outputURL,
                                                                didCreate: didCreate,
                                                                handler: complete)
                } else {
                    complete(nil, outputURL)
                    if !self.preserveOutputFileForCaller {
                        self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                    }
                }
            }
        })
    }

    private func canSaveToPhotoLibrary(_ status: PHAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .limited:
            return true
        default:
            return false
        }
    }

    private func saveVideoToCameraRollAfterAuthorized(outputURL: URL? = nil,
                                                      didCreate: Bool? = nil,
                                                      handler: @escaping (Error?, URL?) -> Void) {
        let capturedOutputURL = outputURL ?? self.videoOutputURL
        let capturedDidCreate = didCreate ?? self.didCreateOutputFile
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)

        if canSaveToPhotoLibrary(status) {
            self.saveVideoToCameraRoll(outputURL: capturedOutputURL,
                                       didCreate: capturedDidCreate,
                                       handler: handler)
        } else {
            PHPhotoLibrary.requestAuthorization(for: .addOnly, handler: { (status) in
                if self.canSaveToPhotoLibrary(status) {
                    self.saveVideoToCameraRoll(outputURL: capturedOutputURL,
                                               didCreate: capturedDidCreate,
                                               handler: handler)
                } else {
                    self.deleteOutputFileIfNeeded(outputURL: capturedOutputURL, didCreate: capturedDidCreate)
                    handler(ScreenRecorderError.photoLibraryAccessNotGranted, nil)
                }
            })
        }
    }

    private func saveVideoToCameraRoll(outputURL: URL?,
                                       didCreate: Bool,
                                       handler: @escaping (Error?, URL?) -> Void) {
        guard let videoOutputURL = outputURL else {
            return handler(nil, nil)
        }

        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: videoOutputURL)
        }, completionHandler: { success, error in
            if let error = error {
                self.deleteOutputFileIfNeeded(outputURL: videoOutputURL, didCreate: didCreate)
                handler(error, nil)
            } else if success {
                handler(nil, videoOutputURL)
                if !self.preserveOutputFileForCaller {
                    self.deleteOutputFileIfNeeded(outputURL: videoOutputURL, didCreate: didCreate)
                }
            } else {
                self.deleteOutputFileIfNeeded(outputURL: videoOutputURL, didCreate: didCreate)
                handler(NSError(domain: "ScreenRecorder",
                                code: -1,
                                userInfo: [NSLocalizedDescriptionKey: "Failed to save video to photo library"]),
                        nil)
            }
        })
    }

    private func deleteOutputFileIfNeeded(outputURL: URL? = nil, didCreate: Bool? = nil) {
        let shouldDelete = didCreate ?? didCreateOutputFile
        guard shouldDelete, let fileURL = outputURL ?? self.videoOutputURL else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            debugPrint("Failed to delete recording file \(fileURL): \(error)")
        }
    }

    private func handleRecordingEndedExternally(error: Error?) {
        stateLock.lock()
        let shouldHandle = isRecording && !stopRequested && !isFinalizingExternally
        if shouldHandle {
            isFinalizingExternally = true
        }
        stateLock.unlock()
        guard shouldHandle else { return }
        recorder.delegate = nil

        let outputURL = videoOutputURL
        let didCreate = didCreateOutputFile
        let hadVideo = videoHasContent

        recorder.stopCapture(handler: { _ in
            self.audioMixerQueue.sync {
                if let mixer = self.audioTrackMixer {
                    self.enqueueAudio(mixer.drain(), finishing: true)
                }
            }

            self.videoWriterInput?.markAsFinished()
            self.audioWriterInput?.markAsFinished()

            guard let writer = self.videoWriter else {
                self.finishExternalStop(
                    outputURL: outputURL,
                    didCreate: didCreate,
                    hadVideo: hadVideo,
                    triggerError: error,
                    finishError: nil,
                    writerFailed: true,
                )
                return
            }

            let deliver: (Error?, Bool) -> Void = { finishError, writerFailed in
                self.finishExternalStop(
                    outputURL: outputURL,
                    didCreate: didCreate,
                    hadVideo: hadVideo,
                    triggerError: error,
                    finishError: finishError,
                    writerFailed: writerFailed,
                )
            }

            if writer.status == .writing {
                writer.finishWriting {
                    if let finishError = writer.error {
                        self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                        deliver(finishError, true)
                        return
                    }
                    deliver(nil, false)
                }
            } else if writer.status == .failed {
                self.deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
                deliver(writer.error, true)
            } else {
                deliver(nil, false)
            }
        })
    }

    private func finishExternalStop(
        outputURL: URL?,
        didCreate: Bool,
        hadVideo: Bool,
        triggerError: Error?,
        finishError: Error?,
        writerFailed: Bool,
    ) {
        stateLock.lock()
        isFinalizingExternally = false
        isRecording = false
        stateLock.unlock()

        let combinedError = triggerError ?? finishError
        if !hadVideo {
            deleteOutputFileIfNeeded(outputURL: outputURL, didCreate: didCreate)
            onExternalStop?(nil, combinedError)
            return
        }
        let exists = outputURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let url: URL? = (!writerFailed && exists) ? outputURL : nil
        onExternalStop?(url, combinedError)
    }

    public func screenRecorder(
        _ screenRecorder: RPScreenRecorder,
        didStopRecordingWithError error: Error,
        previewViewController: RPPreviewViewController?
    ) {
        if !startSettled {
            failPendingStart(
                error,
                outputURL: videoOutputURL,
                didCreate: didCreateOutputFile,
            )
            return
        }
        guard isRecording, !stopRequested else { return }
        handleRecordingEndedExternally(error: error)
    }
}
