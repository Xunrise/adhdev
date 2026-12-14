import XCTest
@testable import ADHDevCore

final class HelperEnvironmentTests: XCTestCase {
    func testMissingDirectoriesAreAppendedOnce() {
        let env = HelperEnvironment.make(base: ["PATH": "/usr/bin:/opt/homebrew/bin", "X": "1"], home: "/h")
        XCTAssertEqual(env["PATH"], "/usr/bin:/opt/homebrew/bin:/h/.local/bin:/h/.cargo/bin")
        XCTAssertEqual(env["X"], "1")
    }

    func testNoPathAtAll() {
        XCTAssertEqual(HelperEnvironment.make(base: [:], home: "/h")["PATH"], "/h/.local/bin:/h/.cargo/bin:/opt/homebrew/bin")
    }
}
