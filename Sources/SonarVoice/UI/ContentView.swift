import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    @State private var showingProfileLibrary = false
    @State private var dropErrorMessage: String?
    @AppStorage("showBandsPanel") private var showBandsPanel = true

    var body: some View {
        @Bindable var model = appModel

        VStack(spacing: 0) {
            WorkspaceTabHeader()
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 6)

            // Native borderless NSTabView hosts Parametric EQ and Voice FX in
            // separate NSHostingViews so switching tabs simply swaps the active
            // NSView without tearing down views or offscreen-compositing both.
            NativeWorkspaceTabHost(
                selectedTab: appModel.selectedTab,
                appModel: appModel,
                onShowProfileLibrary: { showingProfileLibrary = true }
            )
        }
        .frame(minWidth: 740, minHeight: 500)
        .navigationTitle("SonarVoice")
        .toolbar {
            ToolbarItem(placement: .principal) {
                EngineToolbarControls()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingProfileLibrary = true
                } label: {
                    Label("Profiles", systemImage: "list.bullet")
                }
                .help("Manage profiles (create, rename, import, export)")

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { showBandsPanel.toggle() }
                } label: {
                    Label("Bands", systemImage: "sidebar.trailing")
                }
                .help(showBandsPanel ? "Hide the bands panel" : "Show the bands panel")
                .accessibilityLabel(showBandsPanel ? "Hide bands panel" : "Show bands panel")
            }
        }
        .sheet(isPresented: $showingProfileLibrary) {
            ProfileLibraryView()
        }
        .sheet(isPresented: $model.showingShortcutsHelp) {
            ShortcutsHelpView()
        }
        .sheet(isPresented: $model.showingWelcome) {
            WelcomeView()
        }
        .sheet(isPresented: $model.showingTroubleshooting) {
            TroubleshootingView()
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDroppedFiles(urls)
            return true
        }
        .alert("Import Problem", isPresented: Binding(
            get: { dropErrorMessage != nil },
            set: { if !$0 { dropErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { dropErrorMessage = nil }
        } message: {
            Text(dropErrorMessage ?? "")
        }
        .alert(saveErrorTitle, isPresented: Binding(
            get: { appModel.profileSaveError != nil || appModel.micBindingSaveError != nil },
            set: { if !$0 { clearSaveErrors() } }
        )) {
            Button("OK", role: .cancel) { clearSaveErrors() }
        } message: {
            Text(appModel.profileSaveError
                  ?? appModel.micBindingSaveError
                  ?? "Your last edit could not be written to disk.")
        }
    }

    private var saveErrorTitle: String {
        appModel.profileSaveError == nil ? "Couldn’t Save Mic Binding" : "Couldn’t Save Profile"
    }

    private func clearSaveErrors() {
        appModel.clearProfileSaveError()
        appModel.clearMicBindingSaveError()
    }

    private func handleDroppedFiles(_ urls: [URL]) {
        var failures: [String] = []
        for url in urls {
            if (try? appModel.importProfile(from: url)) != nil { continue }
            failures.append(url.lastPathComponent)
        }
        if !failures.isEmpty {
            dropErrorMessage = "Could not import: \(failures.joined(separator: ", ")). Files must be SonarVoice profile JSON."
        }
    }
}

private struct NativeWorkspaceTabHost: NSViewRepresentable {
    let selectedTab: MainWorkspaceTab
    let appModel: AppModel
    let onShowProfileLibrary: () -> Void

    final class Coordinator {
        let eqHost: NSHostingView<AnyView>
        var fxHost: NSHostingView<AnyView>?
        let fxItem: NSTabViewItem
        var activeTab: MainWorkspaceTab = .parametricEQ

        init(appModel: AppModel, onShowProfileLibrary: @escaping () -> Void) {
            self.eqHost = NSHostingView(
                rootView: AnyView(
                    ParametricEQTabView(onShowProfileLibrary: onShowProfileLibrary)
                        .environment(appModel)
                )
            )
            self.eqHost.sizingOptions = []
            self.fxItem = NSTabViewItem(identifier: MainWorkspaceTab.voiceFX)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(appModel: appModel, onShowProfileLibrary: onShowProfileLibrary)
    }

    func makeNSView(context: Context) -> NSTabView {
        let tabView = NSTabView()
        tabView.tabViewType = .noTabsNoBorder
        tabView.drawsBackground = false

        let eqItem = NSTabViewItem(identifier: MainWorkspaceTab.parametricEQ)
        eqItem.view = context.coordinator.eqHost
        tabView.addTabViewItem(eqItem)
        tabView.addTabViewItem(context.coordinator.fxItem)
        tabView.selectTabViewItem(at: 0)
        return tabView
    }

    func updateNSView(_ tabView: NSTabView, context: Context) {
        if selectedTab == .voiceFX && context.coordinator.fxHost == nil {
            let host = NSHostingView(
                rootView: AnyView(
                    VoiceFXTabView()
                        .environment(appModel)
                )
            )
            host.sizingOptions = []
            context.coordinator.fxHost = host
            context.coordinator.fxItem.view = host
        }
        if context.coordinator.activeTab != selectedTab {
            context.coordinator.activeTab = selectedTab
            tabView.selectTabViewItem(at: selectedTab == .parametricEQ ? 0 : 1)
        }
    }
}

private struct ParametricEQTabView: View {
    @Environment(AppModel.self) private var appModel
    @State private var selectedBandID: UUID?
    @AppStorage("showBandsPanel") private var showBandsPanel = true
    let onShowProfileLibrary: () -> Void

    var body: some View {
        let libraryBinding = Binding<Bool>(
            get: { false },
            set: { if $0 { onShowProfileLibrary() } }
        )
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                EngineStatusBanner()
                    .padding(.horizontal)

                VStack(alignment: .leading, spacing: 6) {
                    ProfileControlStrip(
                        compact: false,
                        selectedBandID: $selectedBandID,
                        showingProfileLibrary: libraryBinding
                    )
                    ProfileMetadataStrip()
                }
                .padding(.horizontal)

                FrequencyPane(selectedBandID: $selectedBandID)
                    .padding(.horizontal)

                HStack(alignment: .top, spacing: 12) {
                    GainStagingPanel()
                        .frame(minWidth: 195, maxWidth: .infinity)
                    MeterAndLimiterPanel()
                        .frame(minWidth: 180, idealWidth: 240, maxWidth: 320)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .padding(.top, 4)
            .frame(minWidth: 440, maxWidth: .infinity)

            if showBandsPanel {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bands")
                        .font(.headline)
                        .padding(.top, 4)

                    BandListEditor(selectedBandID: $selectedBandID)

                    HStack {
                        Button("+ Add Band") {
                            if let added = appModel.addBand(EQBand(type: .peaking, frequency: 1000, gain: 0, q: 1.0)) {
                                selectedBandID = added.id
                            }
                        }
                        .disabled(appModel.currentProfile.bands.count >= RealtimeParametricEQ.maxBands)
                        .help(appModel.currentProfile.bands.count >= RealtimeParametricEQ.maxBands
                              ? "Maximum of \(RealtimeParametricEQ.maxBands) bands reached"
                              : "Add a peaking EQ band at 1 kHz")
                        Spacer()
                    }
                    .padding(.bottom, 8)
                }
                .padding(.horizontal, 12)
                .frame(width: 356)
            }
        }
    }
}

private struct VoiceFXTabView: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        VStack(spacing: 0) {
            EngineStatusBanner()
                .padding(.horizontal)
            VoiceFXView(
                controller: appModel.voiceFX,
                isEngineRunning: appModel.isProcessing,
                onStartEngine: { appModel.startEngine() },
                shortcutLegend: appModel.voiceFXShortcutLegend
            )
        }
    }
}

struct WorkspaceTabHeader: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var model = appModel
        HStack(spacing: 10) {
            Picker("Workspace Module", selection: $model.selectedTab) {
                ForEach(MainWorkspaceTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            if appModel.voiceFX.settings.isEnabled {
                Button {
                    appModel.selectedTab = .voiceFX
                } label: {
                    Label(
                        "Voice FX: \(appModel.voiceFX.activePreset?.name ?? "Custom")",
                        systemImage: appModel.voiceFX.activePreset?.iconName ?? "sparkles"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(.accentColor)
                .controlSize(.small)
                .help("Voice FX is active in the signal chain before Parametric EQ. Click to open Voice FX.")
            }

            Spacer()
        }
    }
}

struct ProfileControlStrip: View {
    @Environment(AppModel.self) private var appModel
    let compact: Bool
    @Binding var selectedBandID: UUID?
    @Binding var showingProfileLibrary: Bool

    private var isFactoryModified: Bool {
        appModel.currentProfile.isFactory
            && appModel.profileManager.isFactoryModified(appModel.currentProfile.id)
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            Menu {
                ForEach(appModel.profileManager.profiles) { profile in
                    Button {
                        appModel.selectProfile(id: profile.id)
                    } label: {
                        if profile.id == appModel.profileManager.activeProfileID {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
                Divider()
                if isFactoryModified {
                    Button("Reset Preset to Default") {
                        appModel.resetFactoryPreset(id: appModel.currentProfile.id)
                    }
                }
                Button("Reset to Flat") {
                    selectedBandID = nil
                    if appModel.profileManager.profiles.contains(where: { $0.id == FactoryPresetID.flat }) {
                        appModel.selectProfile(id: FactoryPresetID.flat)
                    } else {
                        appModel.loadProfile(.flat)
                    }
                }
                Divider()
                Button("Bind this profile to current mic") {
                    appModel.bindCurrentProfileToMic()
                }
                Toggle("Manual profile override", isOn: Binding(
                    get: { appModel.manualProfileOverride },
                    set: { appModel.manualProfileOverride = $0 }
                ))
                Button("Manage Profiles…") { showingProfileLibrary = true }
            } label: {
                Text(appModel.currentProfile.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: compact ? 112 : 168, alignment: .leading)
            }
            .fixedSize()
            .accessibilityLabel("Active profile: \(appModel.currentProfile.name)")
            .help("Switch the active EQ profile. Profiles auto-bind to the selected mic unless override is on.")

            if appModel.currentProfile.isFactory {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Built-in factory preset")
                    .accessibilityLabel("Built-in preset")
            }

            if isFactoryModified {
                Button("Reset") {
                    appModel.resetFactoryPreset(id: appModel.currentProfile.id)
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Restore this built-in preset to its shipped default")
            }

            bypassButton

            Picker("A/B compare", selection: Binding(
                get: { appModel.showingB },
                set: { showB in if showB != appModel.showingB { appModel.swapAB() } }
            )) {
                Text("A").tag(false)
                Text("B").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Compare two profiles by ear.")
        }
    }

    @ViewBuilder
    private var bypassButton: some View {
        let helpCopy = "Passes the captured mic through unprocessed — no EQ, gain trim, or limiter."
        if appModel.isBypassed {
            Button("Bypass") {
                appModel.toggleBypass()
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .fixedSize()
            .help(helpCopy)
            .accessibilityLabel("Bypass")
            .accessibilityValue("On")
        } else {
            Button("Bypass") {
                appModel.toggleBypass()
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .help(helpCopy)
            .accessibilityLabel("Bypass")
            .accessibilityValue("Off")
        }
    }
}

struct ProfileMetadataStrip: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let notes = appModel.currentProfile.notes
        if let notes {
            Text(notes)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(notes)
        }
    }
}

private struct FooterCard<Header: View, Content: View>: View {
    let title: String
    @ViewBuilder let headerTrailing: () -> Header
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        @ViewBuilder headerTrailing: @escaping () -> Header = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                headerTrailing()
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.6),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

struct GainStagingPanel: View {
    @Environment(AppModel.self) private var appModel
    @State private var preamp: Double = 0
    @State private var outputGain: Double = 0
    @State private var isDraggingPreamp = false
    @State private var isDraggingOutput = false

    var body: some View {
        FooterCard("Gain Staging") {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Preamp")
                        .font(.callout)
                        .gridColumnAlignment(.trailing)
                    Slider(
                        value: $preamp,
                        in: -12...12,
                        step: 0.1,
                        onEditingChanged: { editing in
                            isDraggingPreamp = editing
                            if !editing {
                                appModel.setPreamp(preamp, persist: true)
                            }
                        }
                    ) {
                        Text("Preamp")
                    }
                    .labelsHidden()
                    .frame(minWidth: 50, maxWidth: .infinity)
                    .accessibilityLabel("Preamp")
                    .onChange(of: preamp) { _, newValue in
                        appModel.setPreamp(newValue, persist: false)
                    }
                    Text(String(format: "%+.1f dB", preamp))
                        .font(.callout)
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                }
                GridRow {
                    Text("Output")
                        .font(.callout)
                        .gridColumnAlignment(.trailing)
                    Slider(
                        value: $outputGain,
                        in: -12...12,
                        step: 0.1,
                        onEditingChanged: { editing in
                            isDraggingOutput = editing
                            if !editing {
                                appModel.setOutputGain(outputGain)
                            }
                        }
                    ) {
                        Text("Output Gain")
                    }
                    .labelsHidden()
                    .frame(minWidth: 50, maxWidth: .infinity)
                    .accessibilityLabel("Output gain")
                    .onChange(of: outputGain) { _, newValue in
                        appModel.setOutputGain(newValue)
                    }
                    Text(String(format: "%+.1f dB", outputGain))
                        .font(.callout)
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                }
            }
            Button("Auto Preamp") {
                appModel.applyAutoPreamp()
                preamp = appModel.preampDB
            }
            .controlSize(.small)
            .help("Set preamp to cancel the largest positive band boost.")
        }
        .onAppear {
            preamp = appModel.preampDB
            outputGain = appModel.outputGainDB
        }
        .onChange(of: appModel.currentProfile.id) { _, _ in
            preamp = appModel.preampDB
        }
        .onChange(of: appModel.preampDB) { _, newValue in
            if !isDraggingPreamp { preamp = newValue }
        }
        .onChange(of: appModel.outputGainDB) { _, newValue in
            if !isDraggingOutput { outputGain = newValue }
        }
    }
}

struct MeterAndLimiterPanel: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var model = appModel
        let metersActive = appModel.isProcessing && appModel.selectedTab == .parametricEQ
        FooterCard("Levels") {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(spacing: 4) {
                    LiveLadderMeter(
                        isActive: metersActive,
                        readPeakDBFS: { appModel.inputPeakDBFS },
                        clipLatched: appModel.inputClipActive)
                    .frame(width: 18, height: 88)
                    .accessibilityLabel("Input level")
                    Text("In")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button(appModel.inputClipActive ? "CLIP" : "—") {
                        appModel.clearInputClipIndicator()
                    }
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .buttonStyle(.plain)
                    .help("Input clip: lower interface or macOS input gain. Analog clipping cannot be undone.")
                }
                VStack(spacing: 4) {
                    LiveLadderMeter(
                        isActive: metersActive,
                        readPeakDBFS: { appModel.outputPeakDBFS },
                        clipLatched: appModel.outputClipActive)
                    .frame(width: 18, height: 88)
                    .accessibilityLabel("Output level")
                    Text("Out")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button(appModel.outputClipActive ? "CLIP" : "—") {
                        appModel.clearOutputClipIndicator()
                    }
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .buttonStyle(.plain)
                    .help("Output clip (post-EQ, pre-sink). Enable the safety limiter or lower preamp.")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Safety limiter", isOn: $model.limiterEnabled)
                        .help("Transparent peak limiter just before the virtual mic. On by default.")
                    if appModel.inputClipActive {
                        Text("Lower interface or macOS input gain.")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .onAppear { appModel.metersVisible = true }
        .onDisappear { appModel.metersVisible = false }
    }
}

struct FrequencyPane: View {
    @Binding var selectedBandID: UUID?
    @Environment(AppModel.self) private var appModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
            if appModel.visualizationsEnabled {
                SpectrumSection()
            }
            FrequencyResponseEditor(selectedBandID: $selectedBandID)
                .padding(6)
        }
        .frame(minHeight: 280, maxHeight: .infinity)
        .onAppear { appModel.spectrumViewVisible = true }
        .onDisappear { appModel.spectrumViewVisible = false }
    }
}

/// Numeric band editor rows: type, frequency, gain, Q, delete. Edits flow
/// through AppModel.updateBand → engine + persistence.
struct BandListEditor: View {
    @Environment(AppModel.self) private var appModel
    @Binding var selectedBandID: UUID?

    var body: some View {
        // Column headers once, instead of cramped per-row unit labels.
        HStack(spacing: 5) {
            Text("Type").frame(width: 102, alignment: .leading)
            Text("Hz").frame(width: 58, alignment: .center)
            Text("dB").frame(width: 46, alignment: .center)
            Text("Q").frame(width: 46, alignment: .center)
            Spacer(minLength: 4)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .accessibilityHidden(true)

        // ScrollView + LazyVStack, deliberately not List: the AppKit-backed
        // List re-measures expensively on every window layout pass, which made
        // unrelated toggles feel laggy (sizeThatFits dominated the profile).
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(appModel.currentProfile.bands.enumerated()), id: \.element.id) { index, band in
                    row(index: index, band: band)
                        .padding(.vertical, 3)
                        .padding(.leading, 10)
                        .padding(.trailing, 8)
                        .background(
                            selectedBandID == band.id ? BandPalette.color(forFrequency: band.frequency).opacity(0.14) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .overlay(alignment: .leading) {
                            // Color tag tying the row to its graph footprint + handle.
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(BandPalette.color(forFrequency: band.frequency))
                                .frame(width: 3)
                                .padding(.vertical, 4)
                                .padding(.leading, 2)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selectedBandID = band.id }
                }
                if appModel.currentProfile.bands.isEmpty {
                    Text("No bands — double-click the curve area or use + Add Band")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .padding(.top, 8)
                }
            }
        }
    }

    @ViewBuilder
    private func row(index: Int, band: EQBand) -> some View {
        let gainUnused = band.type == .lowPass || band.type == .highPass || band.type == .notch
        HStack(spacing: 5) {
            // Units live in the column header row above the list — inline unit
            // labels wrapped vertically at this width and read as clutter.
            Picker("", selection: binding(index, \.type)) {
                ForEach(FilterType.allCases, id: \.self) { type in
                    Text(type.displayName).tag(type)
                }
            }
            .labelsHidden()
            .frame(width: 102)
            .help(band.type.voiceHelp)
            .accessibilityLabel("Band \(index + 1) filter type")

            bandNumericField(
                "Hz",
                value: binding(index, \.frequency),
                format: .number.precision(.fractionLength(0)),
                width: 58,
                accessibilityLabel: "Band \(index + 1) frequency in hertz"
            )

            bandNumericField(
                "dB",
                value: binding(index, \.gain),
                format: .number.precision(.fractionLength(1)),
                width: 46,
                accessibilityLabel: "Band \(index + 1) gain in decibels"
            )
            .disabled(gainUnused)
            .help(gainUnused ? "\(band.type.displayName) filters don't use gain" : "Band gain in dB")

            bandNumericField(
                "Q",
                value: binding(index, \.q),
                format: .number.precision(.fractionLength(2)),
                width: 46,
                accessibilityLabel: "Band \(index + 1) Q factor"
            )

            Spacer(minLength: 4)

            Button {
                if selectedBandID == band.id { selectedBandID = nil }
                appModel.removeBand(at: index)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("Remove band")
            .accessibilityLabel("Remove band \(index + 1)")
        }
        .font(.callout)
    }

    /// Compact numeric field for the band sidebar.
    /// Avoids system `.roundedBorder` chrome (bright silver outlines in dark mode
    /// that also rasterize poorly in marketing snapshots).
    private func bandNumericField<F: ParseableFormatStyle>(
        _ title: String,
        value: Binding<F.FormatInput>,
        format: F,
        width: CGFloat,
        accessibilityLabel: String
    ) -> some View where F.FormatOutput == String {
        TextField(title, value: value, format: format)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(width: width)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            )
            .accessibilityLabel(accessibilityLabel)
    }

    /// Field binding that routes edits through AppModel (engine + persistence).
    private func binding<T>(_ index: Int, _ keyPath: WritableKeyPath<EQBand, T>) -> Binding<T> {
        Binding(
            get: {
                guard appModel.currentProfile.bands.indices.contains(index) else {
                    return EQBand()[keyPath: keyPath]
                }
                return appModel.currentProfile.bands[index][keyPath: keyPath]
            },
            set: { newValue in
                guard appModel.currentProfile.bands.indices.contains(index) else { return }
                var band = appModel.currentProfile.bands[index]
                band[keyPath: keyPath] = newValue
                appModel.updateBand(at: index, band)
            }
        )
    }
}

/// Host for the pre/post spectrum behind the EQ curve.
/// Traces are feed-driven (TimelineView + Canvas); this view only observes engine
/// run-state for the idle caption — not the live spectrum arrays.
struct SpectrumSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
            SpectrumView()
                .padding(.top, 6)
                .padding(.horizontal, 6)
                // Reserve 24 pt below the curve for FrequencyZoneStrip (20 pt + 4 pt spacing)
                // so the spectrum aligns 1:1 with FrequencyGraphCanvas.
                .padding(.bottom, 30)
            if !appModel.isProcessing {
                Text("Start the engine to see the spectrum")
                    .foregroundStyle(.secondary)
            }
        }
        // Analysis enable/disable is owned by the enclosing FrequencyPane so it
        // stays on across visualization-mode switches (this view unmounts when
        // a non-curve mode is selected).
    }
}
