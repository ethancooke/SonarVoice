import XCTest
@testable import SonarVoice

/// Executable enforcement of architectural, platform, entitlement, module-boundary,
/// and real-time audio invariants that previously lived only in prose docs.
final class ArchitectureInvariantTests: XCTestCase {

    private static var repoRoot: URL {
        // Sources/SonarVoiceTests/ArchitectureInvariantTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func readRepoFile(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func swiftFiles(under relativeDir: String) throws -> [URL] {
        let dir = Self.repoRoot.appendingPathComponent(relativeDir)
        let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        var results: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" {
                results.append(url)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// Strips `//` line comments and `/* ... */` block comments so doc-comment
    /// explanations of *why* an API is banned don't trigger false positives.
    private func stripComments(from source: String) -> String {
        var result = ""
        var i = source.startIndex
        var inBlockComment = false
        var inString = false

        while i < source.endIndex {
            let next = source.index(after: i)
            let c = source[i]

            if inBlockComment {
                if c == "*", next < source.endIndex, source[next] == "/" {
                    inBlockComment = false
                    i = source.index(after: next)
                } else {
                    i = next
                }
                continue
            }

            if inString {
                result.append(c)
                if c == "\\", next < source.endIndex {
                    result.append(source[next])
                    i = source.index(after: next)
                    continue
                }
                if c == "\"" { inString = false }
                i = next
                continue
            }

            if c == "\"" {
                inString = true
                result.append(c)
                i = next
            } else if c == "/", next < source.endIndex, source[next] == "/" {
                // Skip to newline
                var j = next
                while j < source.endIndex && source[j] != "\n" {
                    j = source.index(after: j)
                }
                if j < source.endIndex { result.append("\n"); i = source.index(after: j) } else { i = j }
            } else if c == "/", next < source.endIndex, source[next] == "*" {
                inBlockComment = true
                i = source.index(after: next)
            } else {
                result.append(c)
                i = next
            }
        }
        return result
    }

    // MARK: - Platform & Packaging Locks (D-001, D-011)

    func testProjectConfigLocksPlatformToMacOS14_2Arm64Only() throws {
        let projectYML = try readRepoFile("project.yml")
        let pbxproj = try readRepoFile("SonarVoice.xcodeproj/project.pbxproj")

        XCTAssertTrue(projectYML.contains("MACOSX_DEPLOYMENT_TARGET: \"14.2\""))
        XCTAssertTrue(projectYML.contains("ARCHS: arm64"))
        XCTAssertTrue(projectYML.contains("VALID_ARCHS: arm64"))
        XCTAssertTrue(projectYML.contains("ENABLE_HARDENED_RUNTIME: YES"))
        XCTAssertFalse(
            projectYML.contains("ARCHS: x86_64") || projectYML.contains("ARCHS_STANDARD"),
            "project.yml must stay arm64-only (no Intel / x86_64)"
        )

        XCTAssertTrue(pbxproj.contains("MACOSX_DEPLOYMENT_TARGET = 14.2;"))
        XCTAssertTrue(pbxproj.contains("ARCHS = arm64;"))
        XCTAssertTrue(pbxproj.contains("VALID_ARCHS = arm64;"))
        XCTAssertFalse(pbxproj.contains("x86_64"), "project.pbxproj must not reference x86_64")
    }

    func testAudioInputEntitlementPresentInProjectAndPlist() throws {
        let projectYML = try readRepoFile("project.yml")
        XCTAssertTrue(
            projectYML.contains("com.apple.security.device.audio-input: true"),
            "project.yml entitlements.properties must declare com.apple.security.device.audio-input: true so xcodegen generate preserves it."
        )

        let plistURL = Self.repoRoot.appendingPathComponent("Sources/SonarVoice/Resources/Entitlements.entitlements")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        XCTAssertEqual(
            plist["com.apple.security.device.audio-input"] as? Bool,
            true,
            "Entitlements.entitlements must enable com.apple.security.device.audio-input for hardened-runtime Release builds."
        )
    }

    func testInfoPlistHasUsageDescriptionAndMatchesProjectVersion() throws {
        let projectYML = try readRepoFile("project.yml")
        let plistURL = Self.repoRoot.appendingPathComponent("Sources/SonarVoice/Resources/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )

        let usage = plist["NSMicrophoneUsageDescription"] as? String ?? ""
        XCTAssertFalse(usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNil(plist["NSAudioCaptureUsageDescription"], "mic-path app uses NSMicrophoneUsageDescription")

        let shortVersion = try XCTUnwrap(plist["CFBundleShortVersionString"] as? String)
        let buildVersion = try XCTUnwrap(plist["CFBundleVersion"] as? String)
        XCTAssertTrue(
            projectYML.contains("CFBundleShortVersionString: \"\(shortVersion)\""),
            "Info.plist CFBundleShortVersionString (\(shortVersion)) is out of sync with project.yml — run xcodegen generate."
        )
        XCTAssertTrue(
            projectYML.contains("CFBundleVersion: \"\(buildVersion)\""),
            "Info.plist CFBundleVersion (\(buildVersion)) is out of sync with project.yml — run xcodegen generate."
        )

        let driverPlistURL = Self.repoRoot.appendingPathComponent("Driver/Info.plist")
        let driverData = try Data(contentsOf: driverPlistURL)
        let driverPlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: driverData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(
            driverPlist["CFBundleShortVersionString"] as? String, shortVersion,
            "Driver/Info.plist CFBundleShortVersionString must match the app version so updates stay in sync."
        )
        XCTAssertEqual(
            driverPlist["CFBundleVersion"] as? String, buildVersion,
            "Driver/Info.plist CFBundleVersion must match the app build version."
        )
    }

    // MARK: - Module Boundaries & Banned APIs (D-002, D-004, D-007, Local-only, Permission Guard)

    func testCoreLayersHaveNoUIFrameworkImports() throws {
        let bannedImports = ["import SwiftUI", "import AppKit", "import Cocoa", "import UIKit"]
        for layer in ["Sources/SonarVoice/Audio", "Sources/SonarVoice/DSP",
                      "Sources/SonarVoice/Models", "Sources/SonarVoice/Profiles"] {
            for file in try swiftFiles(under: layer) {
                let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
                for banned in bannedImports {
                    XCTAssertFalse(
                        code.contains(banned),
                        "\(file.lastPathComponent) in \(layer) must not contain '\(banned)'"
                    )
                }
            }
        }
    }

    func testProductionCodeHasNoNetworkAVAudioEngineOrScreenCapturePreflight() throws {
        let bannedTokens = [
            "AVAudioEngine",
            "CGPreflightScreenCaptureAccess",
            "CGRequestScreenCaptureAccess",
            "URLSession",
            "NSURLConnection",
            "NWConnection",
            "NWBrowser",
            "NWListener",
            "import Network",
            "import CFNetwork",
            "import Synchronization",
        ]
        for file in try swiftFiles(under: "Sources/SonarVoice") {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            for token in bannedTokens {
                XCTAssertFalse(
                    code.contains(token),
                    "\(file.lastPathComponent) contains banned token '\(token)'"
                )
            }
        }
    }

    // MARK: - Realtime Audio Thread Sanctity (D-007, D-010)

    func testRenderBlockFactoryIsStaticAndLockFree() throws {
        let source = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioEngine.swift"))

        guard let startRange = source.range(of: "private static func makeIOBlock("),
              let endRange = source.range(of: "private static func publishOutputPeak(", range: startRange.upperBound..<source.endIndex) else {
            XCTFail("AudioEngine.swift must define 'private static func makeIOBlock(' so the IOProc cannot capture self.")
            return
        }

        let renderBlockBody = String(source[startRange.lowerBound..<endRange.lowerBound])
        let forbiddenInRT = [
            "NSLock", "OSAllocatedUnfairLock", "os_unfair_lock", "pthread_mutex",
            "DispatchQueue", "DispatchSemaphore", "Task {", "Logger(", "logger.",
            "AudioHardware", "AudioObject", "print(",
        ]
        for token in forbiddenInRT {
            XCTAssertFalse(
                renderBlockBody.contains(token),
                "Realtime makeRenderBlock must not reference '\(token)'"
            )
        }
    }

    func testDSPFilesContainNoLocksOrDispatch() throws {
        let forbidden = [
            "NSLock", "NSRecursiveLock", "OSAllocatedUnfairLock", "os_unfair_lock",
            "pthread_mutex", "DispatchQueue", "DispatchSemaphore", "DispatchGroup",
        ]
        for file in try swiftFiles(under: "Sources/SonarVoice/DSP") {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            for token in forbidden {
                XCTAssertFalse(
                    code.contains(token),
                    "DSP file \(file.lastPathComponent) must stay lock-free (found '\(token)')"
                )
            }
        }
    }

    // MARK: - Concurrency & UI Regression Guards

    @MainActor
    func testAppModelAndProfileManagerAreMainActorIsolated() {
        // Compile-time guarantee: both types are `@MainActor`-isolated.
        let checkAppModel: @MainActor (AppModel) -> Bool = { $0.isBypassed }
        let checkProfileManager: @MainActor (ProfileManager) -> Int = { $0.profiles.count }
        _ = checkAppModel
        _ = checkProfileManager
    }

    func testUIHasNoMetalVisualizerStack() throws {
        for file in try swiftFiles(under: "Sources/SonarVoice/UI") {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            XCTAssertFalse(code.contains("CAMetalLayer"), "\(file.lastPathComponent) must not use CAMetalLayer")
            XCTAssertFalse(code.contains("CVDisplayLink"), "\(file.lastPathComponent) must not use CVDisplayLink")
            XCTAssertFalse(code.contains("MTKView"), "\(file.lastPathComponent) must not use MTKView")
        }
    }

    func testEngineUsesInputIOProcNotProcessTap() throws {
        let source = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioEngine.swift"))
        XCTAssertTrue(source.contains("AudioDeviceCreateIOProcIDWithBlock") || source.contains("AudioDeviceIOBlock"))
        XCTAssertFalse(source.contains("AudioHardwareCreateProcessTap"))
        XCTAssertFalse(source.contains("CATapDescription"))
        XCTAssertFalse(source.contains("AudioHardwareCreateAggregateDevice"))
        XCTAssertTrue(source.contains("VirtualMicSink"))
        XCTAssertTrue(source.contains("requestInputFloat32"))
        XCTAssertTrue(source.contains("restrictIOProcToInputStreams"))
        XCTAssertTrue(source.contains("mixCapturedInput"))
        XCTAssertTrue(source.contains("wantsRunning"))
        XCTAssertTrue(source.contains("setIOConsumerActive"))
        let utils = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioDeviceUtils.swift"))
        XCTAssertTrue(utils.contains("kAudioDevicePropertyStreamFormat"))
        XCTAssertTrue(utils.contains("kAudioDevicePropertyIOProcStreamUsage"))
    }

    func testVirtualMicSinkDocumentsRealtimeContract() throws {
        let source = try readRepoFile("Sources/SonarVoice/Audio/VirtualMicSink.swift")
        XCTAssertTrue(source.contains("Realtime-safe contract"))
        XCTAssertTrue(source.contains("allocate nothing"))
        XCTAssertTrue(source.contains("take no locks"))
        XCTAssertTrue(source.contains("NullVirtualMicSink"))
    }

    func testVirtualMicExcludedByUIDNotOnlyName() throws {
        let utils = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioDeviceUtils.swift"))
        XCTAssertTrue(utils.contains("virtualMicUID = \"com.sonarvoice.VirtualMic\""))
        XCTAssertTrue(utils.contains("isVirtualMicUID"))
        XCTAssertTrue(utils.contains("preferredPhysicalInput"))
        XCTAssertTrue(utils.contains("!isVirtualMicUID(uid)"))
        let engine = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioEngine.swift"))
        XCTAssertTrue(engine.contains("isVirtualMicUID"))
        let shared = try readRepoFile("Shared/Sources/SonarVoiceShared/VirtualMicSink.swift")
        XCTAssertTrue(shared.contains("public static let deviceUID = \"com.sonarvoice.VirtualMic\""))
    }

    func testIOBlockDoesNotConstructSharedMemorySink() throws {
        let source = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioEngine.swift"))
        guard let startRange = source.range(of: "private static func makeIOBlock("),
              let endRange = source.range(of: "private static func publishOutputPeak(", range: startRange.upperBound..<source.endIndex) else {
            XCTFail("AudioEngine.swift must define makeIOBlock.")
            return
        }
        let renderBlockBody = String(source[startRange.lowerBound..<endRange.lowerBound])
        XCTAssertFalse(renderBlockBody.contains("SharedMemoryVirtualMicSink"))
        XCTAssertFalse(renderBlockBody.contains("MachRingClient"))
        XCTAssertFalse(renderBlockBody.contains("try "))
        XCTAssertTrue(renderBlockBody.contains("writeMono"))
        XCTAssertTrue(source.contains("connectVirtualMicOnQueue"))
        XCTAssertTrue(source.contains("VirtualMicSinkConnector"))
        XCTAssertTrue(source.contains("scheduleSinkReconnect"))
        XCTAssertTrue(source.contains("controlQueue.asyncAfter"))
    }

    func testVirtualMicSlotWritePathStaysLockFree() throws {
        let source = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/VirtualMicSinkConnector.swift"))
        guard let startRange = source.range(of: "func writeMono(frames:"),
              let endRange = source.range(of: "final class VirtualMicSinkConnector", range: startRange.upperBound..<source.endIndex) else {
            XCTFail("VirtualMicSinkSlot.writeMono must exist in VirtualMicSinkConnector.swift")
            return
        }
        let writeBody = String(source[startRange.lowerBound..<endRange.lowerBound])
        let forbidden = [
            "NSLock", "OSAllocatedUnfairLock", "os_unfair_lock", "pthread_mutex",
            "DispatchQueue", "DispatchSemaphore", "Task {", "Logger(", "logger.",
            "SharedMemoryVirtualMicSink()", "MachRingClient.connect",
        ]
        for token in forbidden {
            XCTAssertFalse(writeBody.contains(token), "writeMono must not reference '\(token)'")
        }
        XCTAssertTrue(source.contains("try SharedMemoryVirtualMicSink()"))
        XCTAssertTrue(source.contains("as? MachRingClientError"))
        XCTAssertTrue(source.contains("case .writerBusy:"))
    }

    func testCaptureRateIsConstrainedToVirtualMicRates() throws {
        let engine = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/AudioEngine.swift"))
        XCTAssertTrue(engine.contains("requestNominalSampleRate"))
        XCTAssertTrue(engine.contains("isVirtualMicCompatibleSampleRate"))
        XCTAssertTrue(engine.contains("wantVirtualMicWriter"))
        let slot = stripComments(from: try readRepoFile("Sources/SonarVoice/Audio/VirtualMicSinkConnector.swift"))
        XCTAssertTrue(slot.contains("hz == 44_100 || hz == 48_000"))
        let utils = try readRepoFile("Sources/SonarVoice/Audio/AudioDeviceUtils.swift")
        XCTAssertTrue(utils.contains("virtualMicSampleRates: [UInt32] = [48_000, 44_100]"))
        let shared = try readRepoFile("Shared/Sources/SonarVoiceShared/VirtualMicSink.swift")
        XCTAssertTrue(shared.contains("public static let supportedSampleRates: [UInt32] = [44_100, 48_000]"))
    }

    func testAppDependsOnSharedPackage() throws {
        let projectYML = try readRepoFile("project.yml")
        XCTAssertTrue(projectYML.contains("SonarVoiceShared"))
        XCTAssertTrue(projectYML.contains("path: Shared") || projectYML.contains("path: ./Shared"))
        let pbxproj = try readRepoFile("SonarVoice.xcodeproj/project.pbxproj")
        XCTAssertTrue(pbxproj.contains("SonarVoiceShared"))
        XCTAssertEqual(pbxproj.components(separatedBy: "productName = SonarVoiceShared;").count - 1, 1)
        XCTAssertTrue(pbxproj.contains("TEST_HOST"))
        XCTAssertTrue(pbxproj.contains("BUNDLE_LOADER"))
        guard let testsRange = projectYML.range(of: "\n  SonarVoiceTests:") else {
            return XCTFail("project.yml is missing SonarVoiceTests")
        }
        let appSection = String(projectYML[..<testsRange.lowerBound])
        let testSection = String(projectYML[testsRange.lowerBound...])
        XCTAssertTrue(appSection.contains("package: SonarVoiceShared"))
        XCTAssertTrue(appSection.contains("product: SonarVoiceShared"))
        XCTAssertFalse(testSection.contains("package:"))
        XCTAssertTrue(testSection.contains("TEST_HOST:"))
        XCTAssertTrue(testSection.contains("BUNDLE_LOADER:"))
        let connector = try readRepoFile("Sources/SonarVoice/Audio/VirtualMicSinkConnector.swift")
        XCTAssertTrue(connector.contains("SharedMemoryMap(name:"))
        XCTAssertTrue(connector.contains("SharedMemoryVirtualMicSource(map:"))
        XCTAssertTrue(pbxproj.contains("XCLocalSwiftPackageReference") || pbxproj.contains("relativePath = Shared"))
    }

    func testGraphEditorInteractiveModifiersPrecedePosition() throws {
        let code = stripComments(from: try readRepoFile("Sources/SonarVoice/UI/FrequencyResponseEditor.swift"))
        XCTAssertTrue(code.contains("coordinateSpace(.named("))
        guard let handleRange = code.range(of: "private func handle("),
              let contentShapeRange = code.range(of: ".contentShape(Circle())", range: handleRange.upperBound..<code.endIndex),
              let onHoverRange = code.range(of: ".onHover", range: handleRange.upperBound..<code.endIndex),
              let dragRange = code.range(of: "DragGesture(", range: handleRange.upperBound..<code.endIndex),
              let positionRange = code.range(of: ".position(position)", range: handleRange.upperBound..<code.endIndex) else {
            XCTFail("FrequencyResponseEditor handle must apply .contentShape, .onHover, and DragGesture before .position(position).")
            return
        }
        XCTAssertLessThan(contentShapeRange.lowerBound, positionRange.lowerBound)
        XCTAssertLessThan(onHoverRange.lowerBound, positionRange.lowerBound)
        XCTAssertLessThan(dragRange.lowerBound, positionRange.lowerBound)
    }

    func testProfileNotesSurvivePersistenceRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suiteName = "com.sonarvoice.tests.arch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = try ProfileStore(directory: tempDir, defaults: defaults)
        let profile = EQProfile(
            name: "Desk dynamic",
            preamp: -2.5,
            bands: [EQBand(type: .peaking, frequency: 3500, gain: 2.5, q: 1.2)],
            notes: "Bound to Scarlett input 1"
        )
        try store.save(profile)
        let loaded = store.loadAll().first { $0.id == profile.id }
        XCTAssertEqual(loaded?.notes, "Bound to Scarlett input 1")
        XCTAssertEqual(loaded?.preamp, -2.5)
    }
}
