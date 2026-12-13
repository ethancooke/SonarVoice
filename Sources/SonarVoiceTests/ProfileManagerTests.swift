import XCTest
@testable import SonarVoice

@MainActor
final class ProfileManagerTests: XCTestCase {

    private var tempDirectory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileManagerTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "ProfileManagerTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeStore() throws -> ProfileStore {
        try ProfileStore(directory: tempDirectory, defaults: defaults)
    }

    private func makeManager() throws -> ProfileManager {
        ProfileManager(store: try makeStore())
    }

    // MARK: - Seeding & restore

    func testFirstLaunchSeedsPresetsAndActivatesFlat() throws {
        let manager = try makeManager()
        XCTAssertEqual(manager.profiles.count, EQProfile.factoryPresets.count)
        XCTAssertEqual(manager.activeProfile?.name, "Flat")
        XCTAssertTrue(manager.profiles.contains(where: { $0.name == "Dynamic/Broadcast Mic" }))
    }

    func testActiveProfileSurvivesRelaunch() throws {
        let first = try makeManager()
        let bass = try XCTUnwrap(first.profiles.first(where: { $0.name == "Dynamic/Broadcast Mic" }))
        first.setActive(bass.id)

        // New manager over the same store — simulates app relaunch.
        let second = try makeManager()
        XCTAssertEqual(second.activeProfile?.id, bass.id)
        XCTAssertEqual(second.activeProfile?.name, "Dynamic/Broadcast Mic")
    }

    func testUserProfileBandEditPersistsAcrossRelaunch() throws {
        let first = try makeManager()
        let created = first.create(name: "My EQ")
        first.setActive(created.id)

        // Mirror AppModel's edit path: mutate the active profile's bands, then
        // commit via update() (what commitProfileEdit calls).
        var edited = try XCTUnwrap(first.activeProfile)
        edited.bands = [EQBand(type: .peaking, frequency: 200, gain: 6, q: 1.2)]
        first.update(edited)
        XCTAssertEqual(first.activeProfile?.bands.count, 1)

        // Relaunch over the same store.
        let second = try makeManager()
        let reloaded = try XCTUnwrap(second.profiles.first(where: { $0.id == created.id }))
        XCTAssertEqual(reloaded.bands.count, 1, "edited band must persist across relaunch")
        XCTAssertEqual(reloaded.bands.first?.frequency, 200)
        XCTAssertEqual(reloaded.bands.first?.gain, 6)
    }

    func testEmptiedLibraryRecreatesFlatOnLaunch() throws {
        let first = try makeManager()
        let store = try makeStore()
        for profile in first.profiles {
            try store.delete(id: profile.id)
        }

        let second = try makeManager()
        XCTAssertEqual(second.profiles.count, EQProfile.factoryPresets.count)
        XCTAssertTrue(second.profiles.contains(where: { $0.id == FactoryPresetID.flat }))
        XCTAssertEqual(second.activeProfileID, FactoryPresetID.flat)
    }

    func testInMemoryFallbackStillWorks() {
        let manager = ProfileManager(store: nil)
        XCTAssertFalse(manager.profiles.isEmpty)
        XCTAssertNotNil(manager.activeProfile)
        manager.create(name: "Ephemeral")
        XCTAssertTrue(manager.profiles.contains(where: { $0.name == "Ephemeral" }))
    }

    // MARK: - CRUD

    func testCreatePersistsAndDeduplicatesNames() throws {
        let manager = try makeManager()
        let a = manager.create(name: "My Cans")
        let b = manager.create(name: "My Cans")
        XCTAssertEqual(a.name, "My Cans")
        XCTAssertEqual(b.name, "My Cans 2")

        let relaunched = try makeManager()
        XCTAssertTrue(relaunched.profiles.contains(where: { $0.id == a.id }))
        XCTAssertTrue(relaunched.profiles.contains(where: { $0.id == b.id }))
    }

    func testRenamePersistsAndIgnoresEmpty() throws {
        let manager = try makeManager()
        let profile = manager.create(name: "Before")
        manager.rename(profile.id, to: "  After  ")
        XCTAssertEqual(manager.profiles.first(where: { $0.id == profile.id })?.name, "After")

        manager.rename(profile.id, to: "   ")
        XCTAssertEqual(manager.profiles.first(where: { $0.id == profile.id })?.name, "After", "empty rename ignored")

        let relaunched = try makeManager()
        XCTAssertEqual(relaunched.profiles.first(where: { $0.id == profile.id })?.name, "After")
    }

    func testDuplicateCopiesContentWithNewIdentity() throws {
        let manager = try makeManager()
        let bass = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Dynamic/Broadcast Mic" }))
        let copy = try XCTUnwrap(manager.duplicate(bass.id))

        XCTAssertNotEqual(copy.id, bass.id)
        XCTAssertEqual(copy.name, "Dynamic/Broadcast Mic Copy")
        XCTAssertEqual(copy.bands, bass.bands)
        XCTAssertEqual(copy.preamp, bass.preamp)
        XCTAssertFalse(copy.isFavorite)
        XCTAssertFalse(copy.isFactory)
    }

    func testDeleteActiveFallsBackAndPersists() throws {
        let manager = try makeManager()
        let user = manager.create(name: "Disposable")
        manager.setActive(user.id)
        manager.delete(user.id)

        XCTAssertFalse(manager.profiles.contains(where: { $0.id == user.id }))
        XCTAssertNotNil(manager.activeProfile, "deleting the active profile must fall back")

        let relaunched = try makeManager()
        XCTAssertEqual(relaunched.activeProfileID, manager.activeProfileID)
    }

    func testFactoryPresetsSurviveDeleteAllAttempts() throws {
        let manager = try makeManager()
        for profile in manager.profiles {
            manager.delete(profile.id)
        }
        XCTAssertEqual(manager.profiles.count, EQProfile.factoryPresets.count)
        XCTAssertTrue(manager.profiles.contains(where: { $0.id == FactoryPresetID.flat }))
        XCTAssertEqual(manager.activeProfileID, FactoryPresetID.flat)
    }

    func testToggleFavoritePersists() throws {
        let manager = try makeManager()
        let profile = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Rumble & Plosive Cut" }))
        manager.toggleFavorite(profile.id)
        XCTAssertTrue(manager.favorites.contains(where: { $0.id == profile.id }))

        let relaunched = try makeManager()
        XCTAssertTrue(relaunched.favorites.contains(where: { $0.id == profile.id }))
    }

    func testUpdateReplacesContent() throws {
        let manager = try makeManager()
        var profile = manager.create(name: "Editable")
        profile.preamp = -3.5
        profile.bands = [EQBand(type: .peaking, frequency: 2000, gain: 4, q: 2)]
        manager.update(profile)

        let relaunched = try makeManager()
        let loaded = try XCTUnwrap(relaunched.profiles.first(where: { $0.id == profile.id }))
        XCTAssertEqual(loaded.preamp, -3.5)
        XCTAssertEqual(loaded.bands.count, 1)
    }

    func testUpdatePreservesSortedOrderAndStateAcrossParameterAndNameEdits() throws {
        let manager = try makeManager()
        let alpha = manager.create(name: "Alpha Studio")
        var middle = manager.create(name: "Middle Reference")
        let zulu = manager.create(name: "Zulu Monitor")
        manager.toggleFavorite(middle.id)

        let orderBeforeEdit = manager.profiles.map(\.id)
        let expectedSortedNames = manager.profiles.map(\.name).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        XCTAssertEqual(manager.profiles.map(\.name), expectedSortedNames)

        // Parameter-only edit (bands, preamp): fast path skips re-sort
        // while updating in-memory state and persisting to disk.
        middle = try XCTUnwrap(manager.profiles.first(where: { $0.id == middle.id }))
        middle.preamp = -4.25
                middle.bands = [
            EQBand(type: .lowShelf, frequency: 90, gain: 3.5, q: 0.71),
            EQBand(type: .peaking, frequency: 3200, gain: -2.0, q: 1.8)
        ]
        manager.update(middle)

        XCTAssertEqual(manager.profiles.map(\.id), orderBeforeEdit, "non-name edit must preserve exact order")
        let updatedInMemory = try XCTUnwrap(manager.profiles.first(where: { $0.id == middle.id }))
        XCTAssertEqual(updatedInMemory.preamp, -4.25)
        XCTAssertEqual(updatedInMemory.bands.count, 2)
        XCTAssertTrue(updatedInMemory.isFavorite, "favorite state must be preserved")

        // Name-changing update must re-sort so presentation order stays alphabetical.
        var renamed = updatedInMemory
        renamed.name = "000 Front Of List"
        manager.update(renamed)
        XCTAssertEqual(manager.profiles.first?.id, middle.id)
        XCTAssertTrue(manager.profiles.contains(where: { $0.id == alpha.id }))
        XCTAssertTrue(manager.profiles.contains(where: { $0.id == zulu.id }))

        let relaunched = try makeManager()
        let reloaded = try XCTUnwrap(relaunched.profiles.first(where: { $0.id == middle.id }))
        XCTAssertEqual(reloaded.name, "000 Front Of List")
        XCTAssertEqual(reloaded.preamp, -4.25)
        XCTAssertEqual(reloaded.bands, middle.bands)
        XCTAssertTrue(reloaded.isFavorite)
    }

    // MARK: - Favorites ordering & quick switch (4.3)

    func testFavoritesKeepTheOrderTheyWereFavorited() throws {
        let manager = try makeManager()
        let telephone = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Rumble & Plosive Cut" }))
        let bass = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Dynamic/Broadcast Mic" }))

        manager.toggleFavorite(telephone.id)
        manager.toggleFavorite(bass.id)
        XCTAssertEqual(manager.orderedFavorites.map(\.name), ["Rumble & Plosive Cut", "Dynamic/Broadcast Mic"],
                       "favoriting order, not name order")

        let relaunched = try makeManager()
        XCTAssertEqual(relaunched.orderedFavorites.map(\.name), ["Rumble & Plosive Cut", "Dynamic/Broadcast Mic"],
                       "order persists across relaunch")
    }

    func testUnfavoriteAndDeleteRemoveFromOrder() throws {
        let manager = try makeManager()
        let telephone = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Rumble & Plosive Cut" }))
        let bass = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Dynamic/Broadcast Mic" }))
        manager.toggleFavorite(telephone.id)
        manager.toggleFavorite(bass.id)

        manager.toggleFavorite(telephone.id)   // unfavorite
        XCTAssertEqual(manager.orderedFavorites.map(\.name), ["Dynamic/Broadcast Mic"])

        let disposable = manager.create(name: "Disposable Favorite")
        manager.toggleFavorite(disposable.id)
        manager.delete(disposable.id)
        XCTAssertEqual(manager.orderedFavorites.map(\.name), ["Dynamic/Broadcast Mic"])
    }

    func testQuickSwitchListsFavoritesFirstThenRestByName() throws {
        let manager = try makeManager()
        let midScoop = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Condenser De-Harsh" }))
        manager.toggleFavorite(midScoop.id)

        let quick = manager.quickSwitchProfiles
        XCTAssertEqual(quick.first?.name, "Condenser De-Harsh")
        let rest = quick.dropFirst().map(\.name)
        XCTAssertEqual(Array(rest), rest.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        XCTAssertEqual(quick.count, manager.profiles.count, "every profile appears exactly once")
    }

    // MARK: - Import / Export

    func testExportImportRoundTripPreservesContentWithNewIdentity() throws {
        let manager = try makeManager()
        let bass = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Dynamic/Broadcast Mic" }))

        let data = try manager.exportData(for: bass.id)
        let decoded = try ProfileManager.decodeProfile(from: data)
        let imported = manager.importProfile(decoded)

        XCTAssertNotEqual(imported.id, bass.id, "import must mint a new identity")
        XCTAssertEqual(imported.name, "Dynamic/Broadcast Mic 2", "name deduplicated against the original")
        XCTAssertEqual(imported.bands, bass.bands)
        XCTAssertEqual(imported.preamp, bass.preamp)
        XCTAssertEqual(imported.sourceAttribution, bass.sourceAttribution, "attribution preserved verbatim")

        let relaunched = try makeManager()
        XCTAssertTrue(relaunched.profiles.contains(where: { $0.id == imported.id }), "import persists")
    }

    func testImportSameDataTwiceCreatesTwoCopies() throws {
        let manager = try makeManager()
        let flat = try XCTUnwrap(manager.profiles.first(where: { $0.name == "Flat" }))
        let data = try manager.exportData(for: flat.id)

        let first = manager.importProfile(try ProfileManager.decodeProfile(from: data))
        let second = manager.importProfile(try ProfileManager.decodeProfile(from: data))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNotEqual(first.name, second.name)
    }

    func testDecodeRejectsGarbage() {
        XCTAssertThrowsError(try ProfileManager.decodeProfile(from: Data("not json".utf8)))
    }

    func testSanitizeCapsBandsAtRealtimeMaximum() {
        var oversized = EQProfile(name: "Too Many", bands: (0..<24).map { i in
            EQBand(type: .peaking, frequency: 100 + Double(i) * 100, gain: 1, q: 1)
        })
        oversized.isFactory = true // spoof — random UUID must not stay factory
        let (sanitized, truncated) = ProfileManager.sanitize(oversized)
        XCTAssertTrue(truncated)
        XCTAssertEqual(sanitized.bands.count, RealtimeParametricEQ.maxBands)
        XCTAssertFalse(sanitized.isFactory, "isFactory is derived from catalog UUID only")
    }

    func testImportCapsOversizedBandList() throws {
        let manager = try makeManager()
        let oversized = EQProfile(name: "Huge", bands: (0..<20).map { i in
            EQBand(type: .peaking, frequency: 200 + Double(i) * 50, gain: 0.5, q: 1)
        })
        let imported = manager.importProfile(oversized)
        XCTAssertEqual(imported.bands.count, RealtimeParametricEQ.maxBands)
        XCTAssertFalse(imported.isFactory)
    }

    func testSanitizeDerivesFactoryFromCatalogID() {
        var spoofed = EQProfile(id: FactoryPresetID.flat, name: "Flat", isFactory: false)
        let (asFactory, _) = ProfileManager.sanitize(spoofed)
        XCTAssertTrue(asFactory.isFactory)

        spoofed = EQProfile(id: UUID(), name: "User", isFactory: true)
        let (asUser, _) = ProfileManager.sanitize(spoofed)
        XCTAssertFalse(asUser.isFactory)
    }

    func testExportUnknownProfileThrows() throws {
        let manager = try makeManager()
        XCTAssertThrowsError(try manager.exportData(for: UUID()))
    }

    func testProfilesSortedByName() throws {
        let manager = try makeManager()
        manager.create(name: "zzz Last")
        manager.create(name: "AAA First")
        let names = manager.profiles.map(\.name)
        XCTAssertEqual(names, names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
    }

    // MARK: - Factory presets

    func testFactoryCatalogHasExpectedPresets() throws {
        XCTAssertEqual(EQProfile.factoryPresets.count, 6)
        XCTAssertTrue(EQProfile.factoryPresets.allSatisfy(\.isFactory))
        XCTAssertEqual(EQProfile.flat.preamp, 0)
        XCTAssertEqual(
            EQProfile.canonicalFactory(id: FactoryPresetID.dynamicBroadcast)?.preamp,
            GainMath.autoPreampDB(for: EQProfile.canonicalFactory(id: FactoryPresetID.dynamicBroadcast)!.bands),
            accuracy: 1e-9)
    }

    func testRumblePresetIsHighPassPlusLowShelf() throws {
        let rumble = try XCTUnwrap(EQProfile.canonicalFactory(id: FactoryPresetID.rumblePlosive))
        XCTAssertEqual(rumble.bands.count, 2)
        XCTAssertEqual(rumble.bands[0].type, .highPass)
        XCTAssertEqual(rumble.bands[1].type, .lowShelf)
    }

    func testLaptopCleanupHasSpeechPresenceBoost() throws {
        let laptop = try XCTUnwrap(EQProfile.canonicalFactory(id: FactoryPresetID.laptopCleanup))
        XCTAssertTrue(laptop.bands.contains { $0.type == .peaking && $0.frequency == 2800 && $0.gain == 3 })
    }

    func testFactoryPresetCannotBeDeletedOrRenamed() throws {
        let manager = try makeManager()
        let bass = try XCTUnwrap(manager.profiles.first(where: { $0.id == FactoryPresetID.dynamicBroadcast }))
        let countBefore = manager.profiles.count

        manager.delete(bass.id)
        XCTAssertEqual(manager.profiles.count, countBefore)

        manager.rename(bass.id, to: "Renamed Bass")
        XCTAssertEqual(manager.profiles.first(where: { $0.id == bass.id })?.name, "Dynamic/Broadcast Mic")
    }

    func testResetFactoryPresetRestoresCanonicalBands() throws {
        let manager = try makeManager()
        var bass = try XCTUnwrap(manager.profiles.first(where: { $0.id == FactoryPresetID.dynamicBroadcast }))
        bass.bands[0].gain = 12
        bass.preamp = -3
        manager.update(bass)
        XCTAssertTrue(manager.isFactoryModified(FactoryPresetID.dynamicBroadcast))

        let restored = try XCTUnwrap(manager.resetFactoryPreset(FactoryPresetID.dynamicBroadcast))
        let canonical = try XCTUnwrap(EQProfile.canonicalFactory(id: FactoryPresetID.dynamicBroadcast))
        XCTAssertEqual(restored.bands[0].gain, canonical.bands[0].gain)
        XCTAssertEqual(restored.preamp, canonical.preamp)
        XCTAssertFalse(manager.isFactoryModified(FactoryPresetID.dynamicBroadcast))
    }

    func testDuplicateFactoryCreatesEditableUserCopy() throws {
        let manager = try makeManager()
        let copy = try XCTUnwrap(manager.duplicate(FactoryPresetID.dynamicBroadcast))
        XCTAssertFalse(copy.isFactory)
        XCTAssertTrue(copy.name.contains("Dynamic/Broadcast"))
        manager.delete(copy.id)
    }

    /// Regression: the canonical factory presets mint fresh band UUIDs each
    /// process launch. A loaded (on-disk) factory preset therefore has different
    /// band ids than the in-memory canon — it must still read as unmodified.
    func testFactoryPresetNotModifiedWhenOnlyBandIdsDiffer() throws {
        let manager = try makeManager()
        var bass = try XCTUnwrap(manager.profiles.first(where: { $0.id == FactoryPresetID.dynamicBroadcast }))
        bass.bands = bass.bands.map {
            EQBand(id: UUID(), type: $0.type, frequency: $0.frequency, gain: $0.gain, q: $0.q)
        }
        manager.update(bass)
        XCTAssertFalse(manager.isFactoryModified(FactoryPresetID.dynamicBroadcast),
                       "band identity must not count as user modification")
    }

    /// Regression: the name-based legacy cleanup is a one-time migration. After
    /// it has run, a *user* profile that happens to share a factory preset's
    /// name must survive subsequent launches.
    func testUserProfileNamedLikeFactorySurvivesResync() throws {
        let store = try makeStore()
        store.syncFactoryPresets(EQProfile.factoryPresets, obsoleteNames: EQProfile.obsoleteFactoryNames)

        var custom = EQProfile.newUserProfile(name: "Rock")
        custom.bands = [EQBand(type: .peaking, frequency: 500, gain: 3, q: 1)]
        try store.save(custom)

        // Next launch.
        store.syncFactoryPresets(EQProfile.factoryPresets, obsoleteNames: EQProfile.obsoleteFactoryNames)
        XCTAssertTrue(store.loadAll().contains(where: { $0.id == custom.id }),
                      "post-migration sync must not delete user profiles by name")
    }

    func testSyncRemovesObsoleteMidCutAndLegacyDuplicates() throws {
        let store = try makeStore()
        let legacy = EQProfile.newUserProfile(name: "Mid Cut")
        try store.save(legacy)
        var oldBass = EQProfile.newUserProfile(name: "Bass Boost")
        oldBass.bands = [EQBand(type: .lowShelf, frequency: 100, gain: 6, q: 0.707)]
        try store.save(oldBass)
        // Hidden files (e.g. .DS_Store or dotfiles) must be skipped by loadAll().
        try Data("junk".utf8).write(to: tempDirectory.appendingPathComponent(".hidden.json"))

        let synced = store.syncFactoryPresets(EQProfile.factoryPresets, obsoleteNames: EQProfile.obsoleteFactoryNames)
        let onDisk = store.loadAll()
        let names = Set(onDisk.map(\.name))

        XCTAssertEqual(Set(synced.map(\.id)), Set(onDisk.map(\.id)),
                       "syncFactoryPresets return value must match on-disk catalog without a second loadAll()")
        XCTAssertFalse(names.contains("Mid Cut"))
        XCTAssertEqual(onDisk.filter { $0.name == "Dynamic/Broadcast Mic" }.count, 1)
        XCTAssertTrue(onDisk.contains(where: { $0.id == FactoryPresetID.dynamicBroadcast }))
    }
}
