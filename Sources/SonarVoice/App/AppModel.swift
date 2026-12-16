import SwiftUI
import Observation
import SonarVoiceShared
import os.log

enum MainWorkspaceTab: String, CaseIterable, Identifiable {
    case parametricEQ = "Parametric EQ"
    case voiceFX = "Voice FX"

    var id: String { rawValue }
}

/// Central observable application state.
/// Keeps the audio engine at arm's length from SwiftUI while exposing
/// the minimal surface the UI needs.
@MainActor
@Observable
final class AppModel {
    var selectedTab: MainWorkspaceTab = .parametricEQ {
        didSet {
            guard oldValue != selectedTab else { return }
            updateSpectrumEnabled()
            syncOutputLevelPolling(for: engineState)
            voiceFXBridge?.setVoiceFXTabVisible(selectedTab == .voiceFX)
        }
    }
    var isBypassed: Bool = false
    var engineState: AudioEngineState = .idle
    var virtualMicStatus: VirtualMicSinkStatus = .idle
    var driverInstallState: DriverInstallState = DriverInstallChecker.inspect()
    var driverInstallError: String?
    var showingShortcutsHelp: Bool = false
    var showingWelcome: Bool = false
    var showingTroubleshooting: Bool = false

    private static let welcomeSeenKey = "hasSeenWelcome"

    func markWelcomeSeen() {
        userDefaults.set(true, forKey: Self.welcomeSeenKey)
    }
    var isProcessing: Bool { engineState == .running }

    var currentProfile: EQProfile = .flat
    var showingB: Bool = false
    private var aProfileID: UUID?
    private var bProfileID: UUID?

    var preampDB: Double = 0.0 {
        didSet {
            guard oldValue != preampDB else { return }
            audioEngine.setPreamp(preampDB)
        }
    }
    var outputGainDB: Double = 0.0 {
        didSet {
            guard oldValue != outputGainDB else { return }
            audioEngine.setOutputGain(outputGainDB)
        }
    }

    var limiterEnabled: Bool = true {
        didSet {
            guard oldValue != limiterEnabled else { return }
            audioEngine.setLimiterEnabled(limiterEnabled)
            userDefaults.set(limiterEnabled, forKey: Self.limiterEnabledKey)
        }
    }

    var virtualMicChannelMode: VirtualMicChannelMode = .stereoDup {
        didSet {
            guard oldValue != virtualMicChannelMode else { return }
            audioEngine.setVirtualMicChannelMode(virtualMicChannelMode)
            userDefaults.set(Int(virtualMicChannelMode.rawValue), forKey: Self.virtualMicChannelModeKey)
        }
    }

    private static let limiterEnabledKey = "limiterEnabled"
    private static let virtualMicChannelModeKey = "virtualMicChannelMode"

    // MARK: - Dual meters (input pre-EQ, output post-EQ/pre-sink)
    // Peak values are non-observed so 20 Hz polling never invalidates parent
    // SwiftUI panels or triggers NSWindow layout; LiveLadderMeter polls them directly.

    @ObservationIgnored var inputPeakDBFS: Float = -120
    @ObservationIgnored var inputPeakHoldDBFS: Float = -120
    var inputClipActive: Bool = false
    @ObservationIgnored var outputPeakDBFS: Float = -120
    @ObservationIgnored var outputPeakHoldDBFS: Float = -120
    var outputClipActive: Bool = false
    var metersVisible: Bool = false {
        didSet {
            guard oldValue != metersVisible else { return }
            syncOutputLevelPolling(for: engineState)
        }
    }
    /// Menu-bar extra panel is open. Keeps level polling alive after the main window closes.
    var menuBarMeterVisible: Bool = false {
        didSet {
            guard oldValue != menuBarMeterVisible else { return }
            syncOutputLevelPolling(for: engineState)
        }
    }

    static let outputMeterFloorDBFS: Float = MeterLadder.floorDBFS

    @ObservationIgnored private var outputLevelTimer: Timer?
    @ObservationIgnored private var inputClipHoldUntil: Date?
    @ObservationIgnored private var outputClipHoldUntil: Date?

    private(set) var inputSignalStatus: InputSignalStatus = .unknown
    private static let inputSignalPollInterval: TimeInterval = 0.5
    @ObservationIgnored private var inputSignalTimer: Timer?
    @ObservationIgnored private var inputSignalMonitor = InputSignalMonitor(now: Date())

    // MARK: - Input device + channel

    var inputDevices: [AudioInputDevice] = []
    /// Connected explicit pick, or nil while following the system default
    /// (including while an explicit pick is unplugged).
    var selectedInputUID: String? {
        get { selectedInput.explicitUID(in: inputDevices) }
        set { select(SelectedInput(uid: newValue)) }
    }
    private var selectedInput = SelectedInput.systemDefault
    private var cachedDefaultInputUID: String?
    @ObservationIgnored private var suppressBindingPersist = false
    @ObservationIgnored private var appliedEngineUID: String?
    @ObservationIgnored private var appliedLiveUID: String?

    var inputChannelMode: InputChannelMode = .channel1 {
        didSet {
            guard oldValue != inputChannelMode else { return }
            audioEngine.setInputChannelMode(inputChannelMode)
            if !suppressBindingPersist {
                persistCurrentMicBinding()
            }
        }
    }

    /// When true, auto-recall of the bound profile is skipped until the user
    /// binds again or turns override off.
    var manualProfileOverride: Bool = false

    @ObservationIgnored let spectrumFeed = SpectrumFeed()

    private static let visualizationsEnabledKey = "visualizationsEnabled"

    var visualizationsEnabled: Bool = true {
        didSet {
            guard oldValue != visualizationsEnabled else { return }
            userDefaults.set(visualizationsEnabled, forKey: Self.visualizationsEnabledKey)
            updateSpectrumEnabled()
        }
    }

    var spectrumViewVisible: Bool = false {
        didSet { updateSpectrumEnabled() }
    }
    var menuBarVisualizerVisible: Bool = false {
        didSet { updateSpectrumEnabled() }
    }

    private func updateSpectrumEnabled() {
        let eqSpectrumVisible = spectrumViewVisible && selectedTab == .parametricEQ
        let displayOpen = eqSpectrumVisible || menuBarVisualizerVisible
        let enabled = visualizationsEnabled && displayOpen
        audioEngine.setSpectrumEnabled(enabled)
        if !enabled {
            spectrumFeed.clear()
        }
    }

    private(set) var audioEngine: AudioEngineProtocol
    private(set) var profileManager: ProfileManager
    @ObservationIgnored private var voiceFXBridge: AppModelVoiceFXBridge!
    var voiceFX: VoiceFXController { voiceFXBridge.controller }
    var voiceFXShortcutLegend: [(keys: String, label: String)] { VoiceFXHotkeyManager.shortcutLegend }
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var micBindingStore: MicBindingStore?
    @ObservationIgnored private var micBindings: [String: MicBinding] = [:]
    @ObservationIgnored private let deviceCatalog: InputDeviceCatalog
    @ObservationIgnored private var deviceListenerTokens: [Any] = []
    @ObservationIgnored private let bindingLogger = Logger(subsystem: "com.sonarvoice.app", category: "MicBindings")

    init(audioEngine: AudioEngineProtocol = SonarVoiceAudioEngine(),
         profileManager: ProfileManager? = nil,
         micBindingStore: MicBindingStore? = nil,
         deviceCatalog: InputDeviceCatalog = .live,
         userDefaults: UserDefaults = .standard) {
        self.audioEngine = audioEngine
        self.deviceCatalog = deviceCatalog
        self.userDefaults = userDefaults
        self.profileManager = profileManager ?? ProfileManager(store: try? ProfileStore())
        let isIsolatedTestInstance = profileManager != nil
        self.voiceFXBridge = AppModelVoiceFXBridge(
            engine: audioEngine,
            store: isIsolatedTestInstance ? nil : VoiceFXStore(),
            enableGlobalHotkeys: !isIsolatedTestInstance
        )
        if userDefaults.object(forKey: Self.visualizationsEnabledKey) != nil {
            self.visualizationsEnabled = userDefaults.bool(forKey: Self.visualizationsEnabledKey)
        }
        if userDefaults.object(forKey: Self.limiterEnabledKey) != nil {
            self._limiterEnabled = userDefaults.bool(forKey: Self.limiterEnabledKey)
        }
        self.audioEngine.setLimiterEnabled(self.limiterEnabled)
        if let raw = userDefaults.object(forKey: Self.virtualMicChannelModeKey) as? NSNumber,
           let mode = VirtualMicChannelMode(rawValue: raw.uint32Value) {
            self._virtualMicChannelMode = mode
        }
        self.audioEngine.setVirtualMicChannelMode(self.virtualMicChannelMode)

        self.micBindingStore = micBindingStore ?? (try? MicBindingStore())
        if let store = self.micBindingStore {
            self.micBindings = store.loadAll()
        }

        self.audioEngine.onStateChange = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                self.engineState = newState
                self.syncOutputLevelPolling(for: newState)
                self.syncInputSignalPolling(for: newState)
                self.voiceFXBridge.handleEngineStateChange(newState)
                if newState != .running {
                    self.spectrumFeed.clear()
                }
            }
        }
        self.virtualMicStatus = self.audioEngine.virtualMicStatus
        self.audioEngine.onVirtualMicStatusChange = { [weak self] status in
            Task { @MainActor in
                self?.virtualMicStatus = status
            }
        }
        let probeLogging = CommandLine.arguments.contains("--debug-log-spectrum")
        #if DEBUG
        let probeFilePath: String? = {
            guard let i = CommandLine.arguments.firstIndex(of: "--debug-log-spectrum-file"),
                  CommandLine.arguments.indices.contains(i + 1) else { return nil }
            return CommandLine.arguments[i + 1]
        }()
        #else
        let probeFilePath: String? = nil
        #endif
        let probeLogger = Logger(subsystem: "com.sonarvoice.app", category: "SpectrumProbe")
        var lastProbe = Date.distantPast

        self.audioEngine.onSpectrum = { [weak self] pre, post in
            if probeLogging || probeFilePath != nil,
               Date().timeIntervalSince(lastProbe) > 1.0,
               let peak = pre.indices.max(by: { pre[$0] < pre[$1] }) {
                lastProbe = Date()
                let preDB = String(format: "%.2f", pre[peak])
                let postDB = String(format: "%.2f", post[peak])
                if probeLogging {
                    probeLogger.info("probe bin=\(peak) pre=\(preDB, privacy: .public) post=\(postDB, privacy: .public)")
                }
                #if DEBUG
                if let path = probeFilePath {
                    let line = "probe bin=\(peak) pre=\(preDB) post=\(postDB)\n"
                    if let data = line.data(using: .utf8) {
                        if FileManager.default.fileExists(atPath: path) {
                            if let handle = FileHandle(forWritingAtPath: path) {
                                handle.seekToEndOfFile()
                                handle.write(data)
                                try? handle.close()
                            }
                        } else {
                            FileManager.default.createFile(atPath: path, contents: data)
                        }
                    }
                }
                #endif
            }
            guard let self else { return }
            self.spectrumFeed.publish(pre: pre, post: post)
        }
        updateSpectrumEnabled()

        deviceListenerTokens = [
            NotificationObserverToken(name: NSApplication.didBecomeActiveNotification) { [weak self] in
                self?.refreshDriverInstallState()
            },
        ]

        if let active = self.profileManager.activeProfile {
            loadProfile(active, bindToMic: false)
        }

        if let discoveryQueue = deviceCatalog.discoveryQueue {
            startAsyncDeviceDiscovery(on: discoveryQueue)
        } else {
            deviceListenerTokens.append(contentsOf: [
                deviceCatalog.observeDeviceList { [weak self] in
                    MainActor.assumeIsolated { self?.applyCapturedDevice() }
                },
                deviceCatalog.observeDefaultInput { [weak self] in
                    MainActor.assumeIsolated { self?.applyCapturedDevice() }
                },
            ])
            applyCapturedDevice()
        }

        if let importIndex = CommandLine.arguments.firstIndex(of: "--import-profile"),
           CommandLine.arguments.indices.contains(importIndex + 1) {
            let path = CommandLine.arguments[importIndex + 1]
            _ = try? importProfile(from: URL(fileURLWithPath: path))
        }

        if CommandLine.arguments.contains("--autostart-engine") {
            startEngine()
        }

        if !userDefaults.bool(forKey: Self.welcomeSeenKey),
           !CommandLine.arguments.contains("--autostart-engine") {
            showingWelcome = true
        }
    }

    // MARK: - Mic bindings

    /// UID of the device being captured. Bindings load and save under this key.
    var currentInputUID: String? {
        let defaultUID = deviceCatalog.discoveryQueue == nil ? deviceCatalog.defaultUID() : cachedDefaultInputUID
        return selectedInput.liveUID(devices: inputDevices, defaultUID: defaultUID)
    }

    private func select(_ next: SelectedInput) {
        guard next != selectedInput else { return }
        selectedInput = next
        if let queue = deviceCatalog.discoveryQueue {
            reconcileCapturedDevice(defaultUID: cachedDefaultInputUID)
            scheduleAsyncDeviceDiscovery(on: queue)
        } else {
            applyCapturedDevice()
        }
    }

    private func startAsyncDeviceDiscovery(on queue: DispatchQueue) {
        let catalog = deviceCatalog
        queue.async { [weak self] in
            guard self != nil else { return }
            let listToken = catalog.observeDeviceList { [weak self] in
                let devices = catalog.devices()
                let defaultUID = catalog.defaultUID()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.applyDeviceSnapshot(devices: devices, defaultUID: defaultUID)
                    }
                }
            }
            let defaultToken = catalog.observeDefaultInput { [weak self] in
                let devices = catalog.devices()
                let defaultUID = catalog.defaultUID()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.applyDeviceSnapshot(devices: devices, defaultUID: defaultUID)
                    }
                }
            }
            let devices = catalog.devices()
            let defaultUID = catalog.defaultUID()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.deviceListenerTokens.append(contentsOf: [listToken, defaultToken])
                    self.applyDeviceSnapshot(devices: devices, defaultUID: defaultUID)
                }
            }
        }
    }

    private func scheduleAsyncDeviceDiscovery(on queue: DispatchQueue) {
        let catalog = deviceCatalog
        queue.async { [weak self] in
            guard self != nil else { return }
            let devices = catalog.devices()
            let defaultUID = catalog.defaultUID()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.applyDeviceSnapshot(devices: devices, defaultUID: defaultUID)
                }
            }
        }
    }

    private func applyCapturedDevice() {
        applyDeviceSnapshot(devices: deviceCatalog.devices(), defaultUID: deviceCatalog.defaultUID())
    }

    private func applyDeviceSnapshot(devices: [AudioInputDevice], defaultUID: String?) {
        applyDeviceList(devices)
        if cachedDefaultInputUID != defaultUID {
            cachedDefaultInputUID = defaultUID
        }
        refreshDriverInstallState()
        reconcileCapturedDevice(defaultUID: defaultUID)
    }

    private func reconcileCapturedDevice(defaultUID: String?) {
        let engineUID = selectedInput.explicitUID(in: inputDevices)
        let liveUID = selectedInput.liveUID(devices: inputDevices, defaultUID: defaultUID)
        if engineUID != appliedEngineUID {
            appliedEngineUID = engineUID
            audioEngine.selectInputDevice(uid: engineUID)
        }
        guard liveUID != appliedLiveUID else { return }
        appliedLiveUID = liveUID
        recallBinding(for: liveUID)
    }

    private func recallBinding(for uid: String?) {
        guard !manualProfileOverride, let uid, let binding = micBindings[uid] else { return }
        suppressBindingPersist = true
        inputChannelMode = binding.channelMode
        suppressBindingPersist = false
        audioEngine.setInputChannelMode(binding.channelMode)
        if profileManager.profiles.contains(where: { $0.id == binding.profileID }) {
            profileManager.setActive(binding.profileID)
            if let profile = profileManager.activeProfile {
                loadProfile(profile, bindToMic: false)
            }
        }
    }

    func persistCurrentMicBinding() {
        guard let uid = currentInputUID else { return }
        micBindings[uid] = MicBinding(
            deviceUID: uid,
            profileID: currentProfile.id,
            channelMode: inputChannelMode)
        guard let micBindingStore else {
            micBindingSaveError = "Mic binding storage is unavailable — changes will not persist."
            return
        }
        do {
            try micBindingStore.save(micBindings)
            micBindingSaveError = nil
        } catch {
            micBindingSaveError = "Couldn’t save the mic binding: \(error.localizedDescription)"
            bindingLogger.error("Failed to save mic binding: \(error.localizedDescription, privacy: .public)")
        }
    }

    func bindCurrentProfileToMic() {
        manualProfileOverride = false
        persistCurrentMicBinding()
    }

    // MARK: - Profile library

    func selectProfile(id: UUID) {
        profileManager.setActive(id)
        if let profile = profileManager.activeProfile {
            loadProfile(profile)
        }
    }

    func renameProfile(id: UUID, to newName: String) {
        profileManager.rename(id, to: newName)
        if currentProfile.id == id,
           let updated = profileManager.profiles.first(where: { $0.id == id }) {
            currentProfile.name = updated.name
        }
    }

    func toggleFavoriteProfile(id: UUID) {
        profileManager.toggleFavorite(id)
        if currentProfile.id == id,
           let updated = profileManager.profiles.first(where: { $0.id == id }) {
            currentProfile.isFavorite = updated.isFavorite
        }
    }

    func deleteProfile(id: UUID) {
        let wasActive = profileManager.activeProfileID == id
        profileManager.delete(id)
        if wasActive, let profile = profileManager.activeProfile {
            loadProfile(profile)
        }
    }

    @discardableResult
    func importProfile(from url: URL) throws -> EQProfile {
        let data = try Data(contentsOf: url)
        let decoded = try ProfileManager.decodeProfile(from: data)
        let imported = profileManager.importProfile(decoded)
        selectProfile(id: imported.id)
        return imported
    }

    func exportProfile(id: UUID, to url: URL) throws {
        let data = try profileManager.exportData(for: id)
        try data.write(to: url, options: .atomic)
    }

    func resetFactoryPreset(id: UUID) {
        guard let restored = profileManager.resetFactoryPreset(id) else { return }
        if currentProfile.id == id {
            loadProfile(restored)
        }
    }

    func resetAllFactoryPresets() {
        let activeID = profileManager.activeProfileID
        profileManager.resetAllFactoryPresets()
        if let activeID, let restored = profileManager.profiles.first(where: { $0.id == activeID }) {
            loadProfile(restored)
        }
    }

    func updateBand(at index: Int, _ band: EQBand, persist: Bool = true) {
        guard currentProfile.bands.indices.contains(index) else { return }
        currentProfile.bands[index] = band
        audioEngine.loadProfile(currentProfile)
        if persist { commitProfileEdit() }
    }

    @discardableResult
    func addBand(_ band: EQBand = EQBand()) -> EQBand? {
        guard currentProfile.bands.count < RealtimeParametricEQ.maxBands else { return nil }
        currentProfile.bands.append(band)
        audioEngine.loadProfile(currentProfile)
        commitProfileEdit()
        return band
    }

    func removeBand(at index: Int) {
        guard currentProfile.bands.indices.contains(index) else { return }
        currentProfile.bands.remove(at: index)
        audioEngine.loadProfile(currentProfile)
        commitProfileEdit()
    }

    func commitProfileEdit() {
        if currentProfile.preamp != preampDB {
            currentProfile.preamp = preampDB
        }
        profileManager.update(currentProfile)
        persistCurrentMicBinding()
    }

    var profileSaveError: String? { profileManager.lastSaveError }
    func clearProfileSaveError() { profileManager.clearSaveError() }

    private(set) var micBindingSaveError: String?
    func clearMicBindingSaveError() { micBindingSaveError = nil }

    func startEngine() { audioEngine.start() }
    func stopEngine() { audioEngine.stop() }

    func clearInputClipIndicator() {
        var reading = meterReading(
            peak: inputPeakDBFS,
            hold: inputPeakHoldDBFS,
            clip: inputClipActive,
            until: inputClipHoldUntil)
        reading.resetClip()
        inputClipActive = reading.clipActive
        inputClipHoldUntil = reading.clipHoldUntil
        audioEngine.clearInputClipLatch()
    }

    func clearOutputClipIndicator() {
        var reading = meterReading(
            peak: outputPeakDBFS,
            hold: outputPeakHoldDBFS,
            clip: outputClipActive,
            until: outputClipHoldUntil)
        reading.resetClip()
        outputClipActive = reading.clipActive
        outputClipHoldUntil = reading.clipHoldUntil
        audioEngine.clearOutputClipLatch()
    }

    private func syncOutputLevelPolling(for state: AudioEngineState) {
        switch state {
        case .running:
            if MeterLadder.shouldPoll(
                engineRunning: true,
                mainMetersVisible: metersVisible && selectedTab == .parametricEQ,
                menuBarMeterVisible: menuBarMeterVisible) {
                startOutputLevelPolling()
            } else {
                stopOutputLevelPolling()
            }
        case .idle, .failed, .starting:
            stopOutputLevelPolling()
            if state != .starting {
                inputPeakDBFS = Self.outputMeterFloorDBFS
                inputPeakHoldDBFS = Self.outputMeterFloorDBFS
                outputPeakDBFS = Self.outputMeterFloorDBFS
                outputPeakHoldDBFS = Self.outputMeterFloorDBFS
                inputClipActive = false
                outputClipActive = false
                inputClipHoldUntil = nil
                outputClipHoldUntil = nil
            }
        }
    }

    private func startOutputLevelPolling() {
        guard outputLevelTimer == nil else { return }
        let timer = Timer(timeInterval: MeterLadder.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollLevels()
            }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .default)
        outputLevelTimer = timer
        pollLevels()
    }

    private func stopOutputLevelPolling() {
        outputLevelTimer?.invalidate()
        outputLevelTimer = nil
    }

    private func pollLevels() {
        pollOnePeak(
            linear: audioEngine.latestInputPeakLinear(),
            latched: audioEngine.inputClipLatched(),
            clearLatch: { self.audioEngine.clearInputClipLatch() },
            peak: &inputPeakDBFS,
            hold: &inputPeakHoldDBFS,
            clipActive: &inputClipActive,
            holdUntil: &inputClipHoldUntil)
        pollOnePeak(
            linear: audioEngine.latestOutputPeakLinear(),
            latched: audioEngine.outputClipLatched(),
            clearLatch: { self.audioEngine.clearOutputClipLatch() },
            peak: &outputPeakDBFS,
            hold: &outputPeakHoldDBFS,
            clipActive: &outputClipActive,
            holdUntil: &outputClipHoldUntil)
    }

    private func meterReading(peak: Float, hold: Float, clip: Bool, until: Date?) -> MeterLadder.Reading {
        MeterLadder.Reading(peakDBFS: peak, holdDBFS: hold, clipActive: clip, clipHoldUntil: until)
    }

    private func pollOnePeak(
        linear: Float,
        latched: Bool,
        clearLatch: () -> Void,
        peak: inout Float,
        hold: inout Float,
        clipActive: inout Bool,
        holdUntil: inout Date?
    ) {
        var reading = meterReading(peak: peak, hold: hold, clip: clipActive, until: holdUntil)
        let clear = MeterLadder.ingest(
            reading: &reading,
            linearPeak: linear,
            engineLatched: latched,
            now: Date())
        if peak != reading.peakDBFS { peak = reading.peakDBFS }
        if hold != reading.holdDBFS { hold = reading.holdDBFS }
        if clipActive != reading.clipActive { clipActive = reading.clipActive }
        if holdUntil != reading.clipHoldUntil { holdUntil = reading.clipHoldUntil }
        if clear { clearLatch() }
    }

    func toggleEngine() {
        if isProcessing { stopEngine() } else { startEngine() }
    }

    private func syncInputSignalPolling(for state: AudioEngineState) {
        guard state == .running else {
            inputSignalTimer?.invalidate()
            inputSignalTimer = nil
            setInputSignalStatus(.unknown)
            return
        }
        guard inputSignalTimer == nil else { return }
        inputSignalMonitor.reset(now: Date())
        _ = inputSignalMonitor.observe(audioEngine.inputActivity(), now: Date())
        let timer = Timer(timeInterval: Self.inputSignalPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollInputSignal()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        inputSignalTimer = timer
    }

    private func pollInputSignal() {
        let status = inputSignalMonitor.observe(audioEngine.inputActivity(), now: Date())
        setInputSignalStatus(status)
    }

    private func setInputSignalStatus(_ status: InputSignalStatus) {
        if inputSignalStatus != status { inputSignalStatus = status }
    }

    func resetAudioEngine() {
        audioEngine.stop()
        audioEngine.start()
    }

    func refreshInputDevices() {
        if let queue = deviceCatalog.discoveryQueue {
            scheduleAsyncDeviceDiscovery(on: queue)
            return
        }
        applyDeviceList(deviceCatalog.devices())
    }

    private func applyDeviceList(_ devices: [AudioInputDevice]) {
        if inputDevices != devices {
            inputDevices = devices
        }
        if let uid = selectedInputUID, AudioDeviceUtils.isVirtualMicUID(uid) {
            selectedInputUID = nil
        }
    }

    func openPrivacySettings() {
        PermissionHelper.openMicrophonePrivacySettings()
    }

    func toggleBypass() {
        setBypass(!isBypassed)
    }

    func setBypass(_ bypassed: Bool) {
        guard isBypassed != bypassed else { return }
        isBypassed = bypassed
        audioEngine.setBypass(isBypassed)
    }

    func setPreamp(_ db: Double, persist: Bool = true) {
        preampDB = db
        guard persist else { return }
        commitProfileEdit()
    }

    func applyAutoPreamp() {
        setPreamp(GainMath.autoPreampDB(for: currentProfile.bands), persist: true)
    }

    func setOutputGain(_ db: Double) {
        outputGainDB = db
    }

    func loadProfile(_ profile: EQProfile, bindToMic: Bool = true) {
        let sanitized = ProfileManager.sanitize(profile).profile
        currentProfile = sanitized
        if showingB { bProfileID = sanitized.id } else { aProfileID = sanitized.id }
        preampDB = sanitized.preamp
        audioEngine.loadProfile(sanitized)
        if bindToMic, !manualProfileOverride {
            persistCurrentMicBinding()
        }
    }

    func swapAB() {
        if currentProfile.preamp != preampDB {
            currentProfile.preamp = preampDB
            profileManager.update(currentProfile)
        }
        showingB.toggle()
        let slotID = showingB ? bProfileID : aProfileID
        if let id = slotID, let profile = profileManager.profiles.first(where: { $0.id == id }) {
            profileManager.setActive(id)
            loadProfile(profile)
        } else if showingB {
            bProfileID = currentProfile.id
        } else {
            aProfileID = currentProfile.id
        }
    }
}

/// User's input pick. Resolves to the device being captured; an unplugged
/// explicit UID is skipped for capture and saves, and kept so a replug recaptures it.
enum SelectedInput: Equatable {
    case systemDefault
    case device(String)

    init(uid: String?) {
        if let uid {
            self = .device(uid)
        } else {
            self = .systemDefault
        }
    }

    func explicitUID(in devices: [AudioInputDevice]) -> String? {
        guard case .device(let uid) = self,
              !AudioDeviceUtils.isVirtualMicUID(uid),
              devices.contains(where: { $0.uid == uid }) else {
            return nil
        }
        return uid
    }

    func liveUID(devices: [AudioInputDevice], defaultUID: String?) -> String? {
        if let uid = explicitUID(in: devices) { return uid }
        return AudioDeviceUtils.preferredPhysicalInput(
            devices: devices,
            systemDefaultUID: defaultUID)?.uid
    }
}

struct InputDeviceCatalog {
    var devices: () -> [AudioInputDevice]
    var defaultUID: () -> String?
    var observeDeviceList: (@escaping () -> Void) -> Any
    var observeDefaultInput: (@escaping () -> Void) -> Any
    /// When non-nil, CoreAudio discovery and HAL listener registration run
    /// asynchronously on this queue rather than blocking the main thread.
    var discoveryQueue: DispatchQueue?

    init(
        devices: @escaping () -> [AudioInputDevice],
        defaultUID: @escaping () -> String?,
        observeDeviceList: @escaping (@escaping () -> Void) -> Any,
        observeDefaultInput: @escaping (@escaping () -> Void) -> Any,
        discoveryQueue: DispatchQueue? = nil
    ) {
        self.devices = devices
        self.defaultUID = defaultUID
        self.observeDeviceList = observeDeviceList
        self.observeDefaultInput = observeDefaultInput
        self.discoveryQueue = discoveryQueue
    }

    private static let liveDiscoveryQueue = DispatchQueue(
        label: "com.sonarvoice.device-discovery",
        qos: .userInitiated
    )

    static let live = InputDeviceCatalog(
        devices: { AudioDeviceUtils.allInputDevices() },
        defaultUID: {
            guard let id = AudioDeviceUtils.defaultInputDeviceID() else { return nil }
            return AudioDeviceUtils.deviceUID(id)
        },
        observeDeviceList: { handler in
            AudioDeviceUtils.addDeviceListChangeListener(queue: liveDiscoveryQueue, handler)
        },
        observeDefaultInput: { handler in
            AudioDeviceUtils.addDefaultInputChangeListener(queue: liveDiscoveryQueue, handler)
        },
        discoveryQueue: liveDiscoveryQueue
    )
}
