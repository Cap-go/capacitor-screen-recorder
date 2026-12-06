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
}
