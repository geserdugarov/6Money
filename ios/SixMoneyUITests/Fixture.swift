import XCTest

/// The package's fictional CSV exports. The Simulator reads them from the Mac.
enum Fixture {
    static func url(_ name: String, file: String = #filePath) -> URL {
        URL(fileURLWithPath: file)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/OneMoneyCSVTests/Fixtures/\(name)")
    }
}

extension XCTestCase {
    /// Keeps a screenshot with the run's report. `scripts/mac-verify` files it under `name`.
    @MainActor
    func keepScreenshot(of app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
