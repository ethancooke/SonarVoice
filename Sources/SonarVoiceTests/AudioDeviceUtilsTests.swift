import XCTest
@testable import SonarVoice

final class AudioDeviceUtilsTests: XCTestCase {

    func testPickerFilterExcludesVirtualMicUID() {
        XCTAssertEqual(AudioDeviceUtils.virtualMicUID, "com.sonarvoice.VirtualMic")
        XCTAssertTrue(AudioDeviceUtils.isVirtualMicUID("com.sonarvoice.VirtualMic"))
        XCTAssertFalse(AudioDeviceUtils.isVirtualMicUID("BuiltInMicrophoneDevice"))
        XCTAssertFalse(AudioDeviceUtils.isVirtualMicUID("SonarVoice Mic"))
    }

    func testPreferredPhysicalInputSkipsVirtualDefault() {
        let builtIn = AudioInputDevice(
            id: 2, uid: "BuiltInMicrophoneDevice", name: "MacBook Mic", inputChannelCount: 1)
        let interface = AudioInputDevice(
            id: 4, uid: "Scarlett", name: "Scarlett 2i2", inputChannelCount: 2)
        let virtual = AudioInputDevice(
            id: 3, uid: AudioDeviceUtils.virtualMicUID, name: AudioDeviceUtils.virtualMicName,
            inputChannelCount: 2)

        XCTAssertEqual(
            AudioDeviceUtils.preferredPhysicalInput(
                devices: [builtIn, interface],
                systemDefaultUID: AudioDeviceUtils.virtualMicUID)?.uid,
            "BuiltInMicrophoneDevice")
        XCTAssertEqual(
            AudioDeviceUtils.preferredPhysicalInput(
                devices: [builtIn, interface],
                systemDefaultUID: "Scarlett")?.uid,
            "Scarlett")
        XCTAssertNil(
            AudioDeviceUtils.preferredPhysicalInput(
                devices: [virtual],
                systemDefaultUID: AudioDeviceUtils.virtualMicUID))
        XCTAssertNil(
            AudioDeviceUtils.preferredPhysicalInput(
                devices: [],
                systemDefaultUID: "BuiltInMicrophoneDevice"))
    }

    func testVirtualMicCompatibleSampleRates() {
        XCTAssertEqual(AudioDeviceUtils.virtualMicSampleRates, [48_000, 44_100])
        XCTAssertTrue(AudioDeviceUtils.isVirtualMicCompatibleSampleRate(48_000))
        XCTAssertTrue(AudioDeviceUtils.isVirtualMicCompatibleSampleRate(44_100))
        XCTAssertFalse(AudioDeviceUtils.isVirtualMicCompatibleSampleRate(96_000))
        XCTAssertFalse(AudioDeviceUtils.isVirtualMicCompatibleSampleRate(Double.nan))
        XCTAssertEqual(AudioDeviceUtils.virtualMicCompatibleSampleRate(current: 44_100), 44_100)
        XCTAssertEqual(AudioDeviceUtils.virtualMicCompatibleSampleRate(current: 48_000), 48_000)
        XCTAssertEqual(AudioDeviceUtils.virtualMicCompatibleSampleRate(current: 96_000), 48_000)
        XCTAssertEqual(AudioDeviceUtils.virtualMicCompatibleSampleRate(current: Double.nan), 48_000)
    }
}
