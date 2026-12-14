import XCTest
@testable import SonarVoice

final class DriverInstallStatusTests: XCTestCase {

    private func makeDriverBundle(version: String, build: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-driver-test-\(UUID().uuidString)")
        let contents = root.appendingPathComponent("SonarVoice.driver/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.sonarvoice.driver",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return root.appendingPathComponent("SonarVoice.driver")
    }

    func testMissingDriverReportsNotInstalled() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString).driver")
        let state = DriverInstallChecker.inspect(
            driverBundleURL: missing, appVersion: "0.1.0", appBuild: "1")
        XCTAssertEqual(state, .notInstalled)
        XCTAssertTrue(state.needsInstallOrUpdate)
        XCTAssertEqual(state.actionTitle, "Install Driver…")
    }

    func testOlderShortVersionReportsOutdated() throws {
        let driver = try makeDriverBundle(version: "0.2.0", build: "1")
        defer { try? FileManager.default.removeItem(at: driver.deletingLastPathComponent()) }

        let state = DriverInstallChecker.inspect(
            driverBundleURL: driver, appVersion: "0.10.0", appBuild: "1")
        XCTAssertEqual(state, .outdated(installed: "0.2.0", required: "0.10.0"))
        XCTAssertTrue(state.needsInstallOrUpdate)
        XCTAssertEqual(state.actionTitle, "Update Driver…")
    }

    func testOlderBuildNumberWithSameShortVersionReportsOutdated() throws {
        let driver = try makeDriverBundle(version: "0.1.0", build: "1")
        defer { try? FileManager.default.removeItem(at: driver.deletingLastPathComponent()) }

        let state = DriverInstallChecker.inspect(
            driverBundleURL: driver, appVersion: "0.1.0", appBuild: "2")
        XCTAssertEqual(state, .outdated(installed: "0.1.0 (1)", required: "0.1.0 (2)"))
        XCTAssertTrue(state.needsInstallOrUpdate)
    }

    func testMatchingAndNewerVersionsReportReady() throws {
        let driver = try makeDriverBundle(version: "0.2.0", build: "3")
        defer { try? FileManager.default.removeItem(at: driver.deletingLastPathComponent()) }

        XCTAssertEqual(
            DriverInstallChecker.inspect(driverBundleURL: driver, appVersion: "0.2.0", appBuild: "3"),
            .ready(version: "0.2.0"))
        XCTAssertEqual(
            DriverInstallChecker.inspect(driverBundleURL: driver, appVersion: "0.1.0", appBuild: "9"),
            .ready(version: "0.2.0"))
        XCTAssertFalse(DriverInstallState.ready(version: "0.2.0").needsInstallOrUpdate)
    }

    func testVersionComparisonHandlesMultiDigitAndTrailingZeros() {
        XCTAssertEqual(DriverInstallChecker.compareVersions("0.2.0", "0.10.0"), .orderedAscending)
        XCTAssertEqual(DriverInstallChecker.compareVersions("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(DriverInstallChecker.compareVersions("1.2.1", "1.2.0"), .orderedDescending)
        XCTAssertEqual(DriverInstallChecker.compareVersions("0.2.0-beta.1", "0.2.0"), .orderedAscending)
        XCTAssertEqual(DriverInstallChecker.compareVersions("0.2.0", "0.2.0-beta.1"), .orderedDescending)
        XCTAssertEqual(DriverInstallChecker.compareVersions("0.2.1-rc1", "0.2.0"), .orderedDescending)
        XCTAssertEqual(DriverInstallChecker.compareVersions("0.2.0-beta.2", "0.2.0-beta.10"), .orderedAscending)
    }
}
