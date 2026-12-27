import XCTest
@testable import Orbit

final class FewerAdsTests: XCTestCase {
    private let platforms: [TVPlatform] = [.androidTV, .samsung, .lgWebOS]

    func testReleaseOnlyGetsConfirmedGuides() {
        XCTAssertNotNil(FewerAdsGuide.guide(for: .androidTV, includingUnconfirmed: false))
        XCTAssertNil(FewerAdsGuide.guide(for: .samsung, includingUnconfirmed: false))
        XCTAssertNil(FewerAdsGuide.guide(for: .lgWebOS, includingUnconfirmed: false))
        XCTAssertNil(FewerAdsGuide.guide(for: .roku, includingUnconfirmed: true))
    }

    func testEveryStepCanBeFollowed() throws {
        for platform in platforms {
            let guide = try XCTUnwrap(FewerAdsGuide.guide(for: platform, includingUnconfirmed: true))
            XCTAssertTrue(guide.versions.contains { $0.name == guide.defaultVersion })
            XCTAssertEqual(Set(guide.versions.map(\.name)).count, guide.versions.count)

            for version in guide.versions {
                XCTAssertFalse(version.settings.isEmpty, version.name)
                XCTAssertEqual(Set(version.settings.map(\.name)).count, version.settings.count)
                for setting in version.settings {
                    XCTAssertEqual(setting.path.first, "Settings", setting.name)
                    XCTAssertEqual(setting.path.last, setting.name)
                }
            }
        }
    }

    func testUnknownYearFallsBackToTheDefault() throws {
        let guide = try XCTUnwrap(FewerAdsGuide.guide(for: .lgWebOS, includingUnconfirmed: true))
        XCTAssertEqual(guide.version(named: nil).name, "2021–2024")
        XCTAssertEqual(guide.version(named: "1999").name, "2021–2024")
        XCTAssertEqual(guide.version(named: "2025").name, "2025")
    }

    func testChangingTheYearKeepsTheSameSettingWhenItExists() throws {
        let guide = try XCTUnwrap(FewerAdsGuide.guide(for: .lgWebOS, includingUnconfirmed: true))
        let old = guide.version(named: "2021–2024").settings
        let new = guide.version(named: "2025").settings

        // User Agreements is second on older TVs and first on 2025 ones.
        XCTAssertEqual(FewerAdsProgress.index(after: 1, from: old, to: new), 0)
        XCTAssertEqual(FewerAdsProgress.index(after: 0, from: new, to: old), 1)
        // Live Plus isn't on 2025 TVs, so start over.
        XCTAssertEqual(FewerAdsProgress.index(after: 0, from: old, to: new), 0)
        XCTAssertEqual(FewerAdsProgress.index(after: 9, from: old, to: new), 0)
    }
}
