import XCTest
@testable import Mixr

final class AppBundlePathTests: XCTestCase {
    func testTopLevelAppWithAndWithoutTrailingSlash() {
        let safari = "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        XCTAssertTrue(AppResolver.isTopLevelAppBundle(path: safari))
        XCTAssertTrue(AppResolver.isTopLevelAppBundle(path: safari + "/"))
        XCTAssertTrue(AppResolver.isTopLevelAppBundle(path: "/Applications/Music.app"))
    }

    func testNestedHelperAppIsNotTopLevel() {
        XCTAssertFalse(AppResolver.isTopLevelAppBundle(path: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app"))
    }

    func testNonAppBundlesAreNotTopLevel() {
        XCTAssertFalse(AppResolver.isTopLevelAppBundle(path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc"))
        XCTAssertFalse(AppResolver.isTopLevelAppBundle(path: "/usr/sbin/universalaccessd"))
    }
}
