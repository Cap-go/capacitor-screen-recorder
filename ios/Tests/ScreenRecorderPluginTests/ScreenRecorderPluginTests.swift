import XCTest
@testable import ScreenRecorderPlugin

final class ScreenRecorderPluginTests: XCTestCase {
    func testScreenCaptureMonitorLifecycle() {
        let monitor = ScreenCaptureMonitor()
        monitor.start()
        monitor.start()
        XCTAssertFalse(monitor.isCaptured)
        monitor.stop()
    }

    func testVideoContainerFormatFrom() {
        XCTAssertEqual(VideoContainerFormat.from("mov"), .mov)
        XCTAssertEqual(VideoContainerFormat.from("video/quicktime"), .mov)
        XCTAssertEqual(VideoContainerFormat.from("mp4"), .mp4)
        XCTAssertEqual(VideoContainerFormat.from(nil), .mp4)
    }

    func testEvenPixelSizeRoundsToEvenDimensions() {
        let recorder = ScreenRecorder()
        let size = recorder.evenPixelSize(from: CGSize(width: 1179.4, height: 2556.9))
        XCTAssertEqual(size.width, 1178)
        XCTAssertEqual(size.height, 2556)
    }

    func testResolvedVideoPixelSizeUsesExplicitSize() {
        let recorder = ScreenRecorder()
        let size = recorder.resolvedVideoPixelSize(explicit: CGSize(width: 1001, height: 501))
        XCTAssertEqual(size.width, 1000)
        XCTAssertEqual(size.height, 500)
    }
}