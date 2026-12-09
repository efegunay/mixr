import XCTest
@testable import Mixr

final class AppResolverTests: XCTestCase {
    func testTopLevelAppExecutable() {
        let url = AppResolver.outermostAppBundle(inPath: "/Applications/Music.app/Contents/MacOS/Music")
        XCTAssertEqual(url?.path, "/Applications/Music.app")
    }

    func testNestedHelperResolvesToOutermostApp() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(AppResolver.outermostAppBundle(inPath: path)?.path, "/Applications/Google Chrome.app")
    }

    func testPathWithoutAppBundle() {
        XCTAssertNil(AppResolver.outermostAppBundle(inPath: "/usr/bin/afplay"))
        XCTAssertNil(AppResolver.outermostAppBundle(inPath: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"))
    }

    func testFourCC() {
        XCTAssertEqual(UInt32(0x7072_7323).fourCC, "'prs#'")
    }
}
