import XCTest
@testable import MLXRead

// MARK: - Test doubles

final class FakeSelectionReader: SelectionCapturing, @unchecked Sendable {
    var result: SelectionCaptureResult = .text("Hello world.", source: .accessibility)
    var delay: Duration = .zero
    private(set) var captureCount = 0

    func captureSelection() async -> SelectionCaptureResult {
        captureCount += 1
        if delay > .zero {
            try? await Task.sleep(for: delay)
        }
        return result
    }
}

/// Records the player calls and enforces session identity like the real one.
actor FakeAudioPlayer: AudioPlaying {
    private(set) var startedSessions: [UUID] = []
    private(set) var enqueuedChunks: [(UUID, Int)] = []
    private(set) var finishedSessions: [UUID] = []
    private(set) var stopCount = 0
    private(set) var playbackSpeeds: [Double] = []
    private var activeSession: UUID?
    private let failEnqueue: Bool

    init(failEnqueue: Bool = false) { self.failEnqueue = failEnqueue }

    func startSession(_ id: UUID, speed: Double) async throws {
        activeSession = id
        startedSessions.append(id)
        playbackSpeeds.append(speed)
    }

    func enqueue(_ chunk: SpeechAudioChunk, session: UUID) async throws {
        guard session == activeSession else { return }
        if failEnqueue { throw UserFacingSpeechError.audioDeviceUnavailable }
        enqueuedChunks.append((session, chunk.index))
    }

    func finishSession(_ id: UUID) async {
        guard id == activeSession else { return }
        finishedSessions.append(id)
        activeSession = nil
    }

    func stopImmediately() async {
        stopCount += 1
        activeSession = nil
    }
}

/// Engine whose generation can be held open until told to proceed.
actor GatedEngine: SpeechEngine {
    nonisolated let identifier = "gated"
    nonisolated let displayName = "Gated"
    nonisolated let sampleRate: Double = 24_000
    nonisolated let handlesSpeechSpeed: Bool

    private(set) var prepareCount = 0
    private(set) var cancelCount = 0
    private(set) var receivedConfigurations: [SpeechConfiguration] = []
    private(set) var receivedTexts: [String] = []
    let chunkCount: Int
    let chunkDelay: Duration
    let holdPreparation: Bool
    private var preparation: CheckedContinuation<Void, Never>?
    private let holdCancellation: Bool
    private var cancellation: CheckedContinuation<Void, Never>?

    init(chunkCount: Int = 3, chunkDelay: Duration = .milliseconds(20), handlesSpeechSpeed: Bool = false,
         holdPreparation: Bool = false, holdCancellation: Bool = false) {
        self.holdCancellation = holdCancellation
        self.chunkCount = chunkCount
        self.chunkDelay = chunkDelay
        self.handlesSpeechSpeed = handlesSpeechSpeed
        self.holdPreparation = holdPreparation
    }

    func prepare() async throws {
        prepareCount += 1
        if holdPreparation { await withCheckedContinuation { preparation = $0 } }
    }

    func releasePreparation() { preparation?.resume(); preparation = nil }

    nonisolated func generate(
        text: String,
        configuration: SpeechConfiguration
    ) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
        let count = chunkCount
        let delay = chunkDelay
        return AsyncThrowingStream { continuation in
            let task = Task {
                await self.record(configuration, text: text)
                for i in 0..<count {
                    do {
                        try await Task.sleep(for: delay)
                        try Task.checkCancellation()
                    } catch {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    continuation.yield(SpeechAudioChunk(samples: [0.1, 0.2], sampleRate: 24_000, index: i))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func cancel() async {
        cancelCount += 1
        if holdCancellation && cancelCount == 1 {
            await withCheckedContinuation { cancellation = $0 }
        }
    }

    func releaseCancellation() { cancellation?.resume(); cancellation = nil }

    private func record(_ configuration: SpeechConfiguration, text: String) {
        receivedConfigurations.append(configuration)
        receivedTexts.append(text)
    }
}

private struct EchoingFailureEngine: SpeechEngine {
    let identifier = "echoing-failure"
    let displayName = "Echoing failure fixture"
    let sampleRate: Double = 24_000
    func prepare() async throws {}
    func cancel() async {}
    func generate(text: String, configuration: SpeechConfiguration) -> AsyncThrowingStream<SpeechAudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: NSError(domain: "TestEngine", code: 1,
                                                  userInfo: [NSLocalizedDescriptionKey: text]))
        }
    }
}

// MARK: - Tests

@MainActor
final class SpeechCoordinatorTests: XCTestCase {

    func testMenuReadingDoesNotWaitForShortcutRecoveryAndNewShortcutCapturesNewText() async throws {
        let selection = FakeSelectionReader()
        let engine = GatedEngine(chunkCount: 1)
        let player = FakeAudioPlayer()
        let saved = SpeechConfiguration(voice: "serena", speed: 1.25, language: "de")
        let coordinator = SpeechCoordinator(selection: selection, player: player,
            engineProvider: { engine }, configurationProvider: { saved })
        let hotkey = TestHotkey()
        hotkey.becomesActive = false
        hotkey.handler = { coordinator.toggle() }
        let access = SelectionAccessService(hotkey: hotkey, checkTrust: { true })
        coordinator.availabilityCheck = { access.hasCurrentPermission ? nil : .permissionRequired }
        for _ in 0..<3 { access.refresh() }
        XCTAssertEqual(access.shortcutStatus, .unavailable)
        selection.result = .text("A public garden passage.", source: .accessibility)
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .idle }

        access.retryShortcut()
        XCTAssertEqual(access.shortcutStatus, .starting)
        selection.result = .text("A second public garden passage.", source: .accessibility)
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .idle }
        XCTAssertEqual(access.shortcutStatus, .starting)

        hotkey.isRunning = true
        access.refresh()
        XCTAssertEqual(selection.captureCount, 2, "Recovery cannot capture or replay text")
        selection.result = .text("A newly selected public passage.", source: .accessibility)
        hotkey.press()
        try await waitUntil { coordinator.state == .idle }
        let texts = await engine.receivedTexts
        let configurations = await engine.receivedConfigurations
        XCTAssertEqual(texts, ["A public garden passage.", "A second public garden passage.", "A newly selected public passage."])
        XCTAssertEqual(configurations, [saved, saved, saved])
    }

    func testReadRevalidatesPermissionAndAssetsAfterTheMenuWasReady() async {
        for unavailable in [SpeechState.permissionRequired, .modelRequired] {
            let selection = FakeSelectionReader()
            let engine = GatedEngine()
            let coordinator = makeCoordinator(selection: selection, engine: engine)
            var gate: SpeechState?
            coordinator.availabilityCheck = { gate }
            coordinator.refreshAvailability()
            XCTAssertEqual(coordinator.state, .idle)
            gate = unavailable
            coordinator.beginReadingSelection()
            XCTAssertEqual(coordinator.state, unavailable)
            XCTAssertEqual(selection.captureCount, 0)
            let preparations = await engine.prepareCount
            XCTAssertEqual(preparations, 0)
        }
    }

    func testPrerequisitesAreCheckedAgainAfterCaptureAndPreparationSuspend() async throws {
        for afterPreparation in [false, true] {
            for blocked in [SpeechState.permissionRequired, .modelRequired] {
                let selection = FakeSelectionReader()
                if !afterPreparation { selection.delay = .milliseconds(80) }
                let player = FakeAudioPlayer()
                let engine = GatedEngine(holdPreparation: afterPreparation)
                let coordinator = makeCoordinator(selection: selection, player: player, engine: engine)
                var gate: SpeechState?
                coordinator.availabilityCheck = { gate }
                coordinator.beginReadingSelection()
                if afterPreparation {
                    while await engine.prepareCount == 0 { await Task.yield() }
                }
                gate = blocked
                if afterPreparation { await engine.releasePreparation() }
                try await waitUntil { coordinator.state == blocked }
                let sessions = await player.startedSessions
                XCTAssertTrue(sessions.isEmpty)
                gate = nil
                coordinator.refreshAvailability()
                XCTAssertEqual(coordinator.state, .idle)
                XCTAssertEqual(selection.captureCount, 1, "Restored availability cannot replay the read")
            }
        }
    }

    func testEngineErrorCannotExposeSelectionAndSurvivesUnrelatedRefresh() async throws {
        let marker = "PUBLIC-READING-MARKER-\(UUID().uuidString)"
        let selection = FakeSelectionReader()
        selection.result = .text(marker, source: .accessibility)
        let player = FakeAudioPlayer()
        let coordinator = makeCoordinator(selection: selection, player: player, engine: EchoingFailureEngine())
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .failed(.synthesisFailed) }
        for _ in 0..<3 {
            coordinator.refreshAvailability()
            XCTAssertEqual(coordinator.state, .failed(.synthesisFailed))
        }
        XCTAssertFalse(String(reflecting: coordinator.state).contains(marker))
        XCTAssertFalse(UserFacingSpeechError.synthesisFailed.localizedDescription.contains(marker))
        let chunks = await player.enqueuedChunks
        XCTAssertTrue(chunks.isEmpty)
        XCTAssertNil(coordinator.activeConfiguration)
    }

    func testStopWhileShortcutUnavailableLeavesNoLateAudioOrAutomaticRestart() async throws {
        let selection = FakeSelectionReader()
        let player = FakeAudioPlayer()
        let engine = GatedEngine(chunkCount: 50, chunkDelay: .milliseconds(15))
        let coordinator = makeCoordinator(selection: selection, player: player, engine: engine)
        let hotkey = TestHotkey()
        hotkey.becomesActive = false
        let access = SelectionAccessService(hotkey: hotkey, checkTrust: { true })
        for _ in 0..<3 { access.refresh() }
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .playing }
        coordinator.stop()
        try await waitUntil { coordinator.state == .idle }
        let before = await player.enqueuedChunks.count
        hotkey.becomesActive = true
        access.retryShortcut()
        try await Task.sleep(for: .milliseconds(120))
        let after = await player.enqueuedChunks.count
        XCTAssertEqual(after, before)
        XCTAssertEqual(selection.captureCount, 1)
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testPublicMarkersStayOutOfDiagnosticsPreferencesAndReportPayloads() async throws {
        var markers: [String] = []
        for outcome in ["complete", "fail", "stop"] {
            let marker = "PUBLIC-PRIVACY-\(outcome)-\(UUID().uuidString)"
            markers.append(marker)
            let selection = FakeSelectionReader()
            selection.result = .text(marker, source: .accessibility)
            let engine: any SpeechEngine = outcome == "fail" ? EchoingFailureEngine()
                : GatedEngine(chunkCount: outcome == "stop" ? 50 : 1)
            let coordinator = makeCoordinator(selection: selection, engine: engine)
            coordinator.beginReadingSelection()
            if outcome == "stop" {
                try await waitUntil { coordinator.state == .playing }
                coordinator.stop()
            }
            try await waitUntil { !coordinator.state.isBusy }
            XCTAssertFalse(String(reflecting: coordinator.state).contains(marker))
            XCTAssertFalse(coordinator.state.displayName.contains(marker))
        }
        let after = UserDefaults.standard.persistentDomain(forName: Constants.bundleIdentifier) ?? [:]
        let preferences = try PropertyListSerialization.data(fromPropertyList: after, format: .xml, options: 0)
        for marker in markers { XCTAssertNil(preferences.range(of: Data(marker.utf8))) }

        let bundle = DebugBundle(appState: AppState())
        let zip = try bundle.makeZip()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mlxread-privacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("probe.zip")
        try zip.write(to: archive)
        let extracted = root.appendingPathComponent("extracted")
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, extracted.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: [.isRegularFileKey]))
        var diagnosticFiles = 0
        for case let file as URL in files {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            diagnosticFiles += 1
            let content = try Data(contentsOf: file)
            for marker in markers { XCTAssertNil(content.range(of: Data(marker.utf8)), file.lastPathComponent) }
        }
        XCTAssertEqual(diagnosticFiles, 2, "Inspect both report.json and log.txt after decompression")
        let payload = ReportSender.multipartBody(boundary: "privacy-test",
            fields: .init(email: "", description: "Public fixture verification", appVersion: bundle.appVersion,
                          osVersion: bundle.osVersion), zip: zip)
        for marker in markers {
            XCTAssertFalse(bundle.summary.contains(marker))
            XCTAssertNil(payload.range(of: Data(marker.utf8)))
        }
    }

    private func makeCoordinator(
        selection: FakeSelectionReader = FakeSelectionReader(),
        player: FakeAudioPlayer = FakeAudioPlayer(),
        engine: any SpeechEngine
    ) -> SpeechCoordinator {
        SpeechCoordinator(
            selection: selection,
            player: player,
            engineProvider: { engine },
            configurationProvider: { SpeechConfiguration() },
            maximumLengthProvider: { 1000 }
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testHappyPathTransitionsAndPlaysAllChunks() async throws {
        let player = FakeAudioPlayer()
        let engine = GatedEngine(chunkCount: 3)
        let coordinator = makeCoordinator(player: player, engine: engine)

        XCTAssertEqual(coordinator.state, .idle)
        coordinator.beginReadingSelection()
        XCTAssertTrue(coordinator.state.isBusy)

        try await waitUntil { coordinator.state == .idle }
        let chunks = await player.enqueuedChunks
        let finished = await player.finishedSessions
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.map(\.1), [0, 1, 2], "chunks must play in order")
        XCTAssertEqual(finished.count, 1)
    }

    func testSampleRequiresModelButNotSelectionPermission() async throws {
        let engine = GatedEngine(chunkCount: 1)
        let coordinator = makeCoordinator(engine: engine)
        coordinator.availabilityCheck = { .permissionRequired }
        coordinator.sampleAvailabilityCheck = { _ in .modelRequired }
        coordinator.speakSample("A local preview.")
        XCTAssertEqual(coordinator.state, .modelRequired)
        let prepareCount = await engine.prepareCount
        XCTAssertEqual(prepareCount, 0)

        coordinator.sampleAvailabilityCheck = { _ in nil }
        coordinator.speakSample("A local preview.")
        XCTAssertEqual(coordinator.state, .preparing)
        try await waitUntil { !coordinator.state.isBusy }
        let prepared = await engine.prepareCount
        XCTAssertEqual(prepared, 1)
        XCTAssertEqual(coordinator.state, .permissionRequired)
    }

    func testEmptyPreviewDoesNotStartAnEngine() async throws {
        let engine = GatedEngine()
        let coordinator = makeCoordinator(engine: engine)
        coordinator.speakSample(" \n ")
        XCTAssertEqual(coordinator.state, .idle)
        let prepareCount = await engine.prepareCount
        XCTAssertEqual(prepareCount, 0)
    }

    func testPreviewUsesItsOwnVoiceThenReadingKeepsTheSavedVoice() async throws {
        let engine = GatedEngine(chunkCount: 1)
        let saved = SpeechConfiguration(voice: "ryan", language: "en-US", delivery: .natural)
        let preview = SpeechConfiguration(voice: "aiden", language: "en-US", delivery: .narration)
        let coordinator = SpeechCoordinator(
            selection: FakeSelectionReader(), player: FakeAudioPlayer(),
            engineProvider: { engine }, configurationProvider: { saved }
        )
        var checkedVoice: String?
        coordinator.sampleAvailabilityCheck = { configuration in
            checkedVoice = configuration.voice
            return nil
        }
        coordinator.speakSample("Compare this voice.", configuration: preview)
        XCTAssertEqual(checkedVoice, "aiden")
        XCTAssertEqual(coordinator.activeConfiguration, preview)
        try await waitUntil { !coordinator.state.isBusy }
        coordinator.beginReadingSelection()
        XCTAssertEqual(coordinator.activeConfiguration, saved)
        try await waitUntil { !coordinator.state.isBusy }
        let received = await engine.receivedConfigurations
        XCTAssertEqual(received, [preview, saved])
    }

    func testNativeSpeedIsNotAppliedTwiceAndConfigurationIsFrozen() async throws {
        for nativeSpeed in [true, false] {
            let player = FakeAudioPlayer()
            let engine = GatedEngine(chunkCount: 1, handlesSpeechSpeed: nativeSpeed)
            var chosenSpeed = 1.5
            let coordinator = SpeechCoordinator(
                selection: FakeSelectionReader(), player: player,
                engineProvider: { engine },
                configurationProvider: { SpeechConfiguration(speed: chosenSpeed) }
            )
            coordinator.speakSample("A stable preview.")
            chosenSpeed = 0.8
            XCTAssertEqual(coordinator.activeConfiguration?.speed, 1.5)
            try await waitUntil { coordinator.state == .idle }
            let speeds = await player.playbackSpeeds
            XCTAssertEqual(speeds, [nativeSpeed ? 1.0 : 1.5])
            XCTAssertNil(coordinator.activeConfiguration)
        }
    }

    func testStopCancelsTheEngineThatStartedTheRead() async throws {
        let original = GatedEngine(chunkCount: 50, chunkDelay: .milliseconds(50))
        let replacement = GatedEngine()
        var selected: any SpeechEngine = original
        let coordinator = SpeechCoordinator(
            selection: FakeSelectionReader(), player: FakeAudioPlayer(),
            engineProvider: { selected }, configurationProvider: { SpeechConfiguration() }
        )
        coordinator.speakSample("Keep the original reading cancellable.")
        try await waitUntil { coordinator.state == .playing }
        selected = replacement
        coordinator.stop()
        try await waitUntil { coordinator.state == .idle }
        let originalCancellations = await original.cancelCount
        let replacementCancellations = await replacement.cancelCount
        XCTAssertEqual(originalCancellations, 1)
        XCTAssertEqual(replacementCancellations, 0)
    }

    func testStopDuringGenerationCancelsAndReturnsToIdle() async throws {
        let player = FakeAudioPlayer()
        let engine = GatedEngine(chunkCount: 50, chunkDelay: .milliseconds(30))
        let coordinator = makeCoordinator(player: player, engine: engine)

        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .playing || coordinator.state == .generating }

        coordinator.toggle() // second Option–Escape
        try await waitUntil { coordinator.state == .idle }

        let stops = await player.stopCount
        let cancels = await engine.cancelCount
        XCTAssertGreaterThanOrEqual(stops, 1)
        XCTAssertGreaterThanOrEqual(cancels, 1)
        let enqueued = await player.enqueuedChunks
        XCTAssertLessThan(enqueued.count, 50, "generation should have been cut short")
    }

    func testPlaybackFailureDrainsDecoderBeforeFailureOrQuit() async throws {
        for quit in [false, true] {
            let engine = GatedEngine(holdCancellation: true)
            let coordinator = makeCoordinator(player: FakeAudioPlayer(failEnqueue: true), engine: engine)
            coordinator.speakSample("Synthetic audio failure.")
            let deadline = Date().addingTimeInterval(5)
            while await engine.cancelCount == 0 {
                guard Date() < deadline else { return XCTFail("Decoder cancellation did not start") }
                await Task.yield()
            }
            XCTAssertEqual(coordinator.state, .generating)
            let drain = quit ? coordinator.prepareForTermination() : nil
            if quit {
                XCTAssertNotNil(drain)
                XCTAssertEqual(coordinator.state, .stopping)
            }
            await engine.releaseCancellation()
            await drain?.value
            try await waitUntil { !coordinator.state.isBusy }
            XCTAssertEqual(coordinator.state, quit ? .idle : .failed(.audioDeviceUnavailable))
            let cancellations = await engine.cancelCount
            XCTAssertEqual(cancellations, 1)
        }
    }

    func testQuitJoinsPendingWorkAndPreventsNewReads() async throws {
        for alreadyStopping in [false, true] {
            let engine = GatedEngine(holdPreparation: true)
            let player = FakeAudioPlayer()
            let coordinator = makeCoordinator(player: player, engine: engine)
            coordinator.speakSample("Synthetic quit test.")
            let deadline = Date().addingTimeInterval(5)
            while await engine.prepareCount == 0 {
                guard Date() < deadline else { return XCTFail("Preparation did not start") }
                await Task.yield()
            }
            if alreadyStopping { coordinator.stop() }
            let drain = try XCTUnwrap(coordinator.prepareForTermination())
            XCTAssertEqual(coordinator.state, .stopping)
            var completed = false
            let waiter = Task {
                await drain.value
                completed = true
            }
            while await player.stopCount == 0 {
                guard Date() < deadline else { return XCTFail("Playback did not stop") }
                await Task.yield()
            }
            await Task.yield()
            XCTAssertFalse(completed)
            let stops = await player.stopCount
            XCTAssertEqual(stops, 1)
            await engine.releasePreparation()
            await waiter.value
            XCTAssertTrue(completed)
            XCTAssertNil(coordinator.prepareForTermination())
            coordinator.toggle()
            coordinator.speakSample("No new work while quitting.")
            XCTAssertEqual(coordinator.state, .idle)
            let cancellations = await engine.cancelCount
            XCTAssertEqual(cancellations, 1)
        }
    }

    func testRepeatedStopKeepsPreparationOwnedUntilItCompletes() async throws {
        let player = FakeAudioPlayer()
        let original = GatedEngine(holdPreparation: true)
        let replacement = GatedEngine()
        var selected: any SpeechEngine = original
        let coordinator = SpeechCoordinator(
            selection: FakeSelectionReader(), player: player,
            engineProvider: { selected }, configurationProvider: { SpeechConfiguration() }
        )
        coordinator.speakSample("A cold preview is still preparing.")
        // The actor enters prepare before accepting this subsequent message.
        while await original.prepareCount == 0 { await Task.yield() }
        coordinator.stop()
        coordinator.stop()
        coordinator.toggle()
        try await Task.sleep(for: .milliseconds(50))
        selected = replacement
        coordinator.speakSample("A different model must wait for cleanup.")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(coordinator.state, .stopping)
        let replacementLoads = await replacement.prepareCount
        let cancellations = await original.cancelCount
        let audioStops = await player.stopCount
        XCTAssertEqual(replacementLoads, 0)
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(audioStops, 1, "Playback stops without waiting for model preparation")
        await original.releasePreparation()
        try await waitUntil { coordinator.state == .idle }
        coordinator.speakSample("The next model can now prepare.")
        try await waitUntil { coordinator.state == .playing }
        let resumedLoads = await replacement.prepareCount
        XCTAssertEqual(resumedLoads, 1)
        coordinator.stop()
        try await waitUntil { coordinator.state == .idle }
    }

    func testToggleStartsWhenIdleAndStopsWhenBusy() async throws {
        let engine = GatedEngine(chunkCount: 100, chunkDelay: .milliseconds(20))
        let coordinator = makeCoordinator(engine: engine)

        coordinator.toggle()
        XCTAssertTrue(coordinator.state.isBusy)
        try await waitUntil { coordinator.state == .playing || coordinator.state == .generating }
        coordinator.toggle()
        try await waitUntil { coordinator.state == .idle }
    }

    func testStaleGenerationChunksNeverReachNewSession() async throws {
        let player = FakeAudioPlayer()
        let engine = GatedEngine(chunkCount: 30, chunkDelay: .milliseconds(15))
        let coordinator = makeCoordinator(player: player, engine: engine)

        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .playing || coordinator.state == .generating }
        let firstSession = await player.startedSessions.first

        coordinator.stop()
        try await waitUntil { coordinator.state == .idle }

        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .idle }

        let sessions = await player.startedSessions
        XCTAssertEqual(sessions.count, 2)
        let chunks = await player.enqueuedChunks
        let secondSession = sessions[1]
        // After the second session started, no chunk tagged with the first
        // session may appear later in the enqueue log.
        if let lastFirstIdx = chunks.lastIndex(where: { $0.0 == firstSession }),
           let firstSecondIdx = chunks.firstIndex(where: { $0.0 == secondSession }) {
            XCTAssertLessThan(lastFirstIdx, firstSecondIdx, "stale chunk leaked into newer session")
        }
    }

    func testNoSelectionProducesFailedState() async throws {
        let selection = FakeSelectionReader()
        selection.result = .noSelection
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine())

        coordinator.beginReadingSelection()
        try await waitUntil {
            if case .failed(let err) = coordinator.state { return err == .noSelectionFound }
            return false
        }
    }

    func testPermissionDeniedMapsToPermissionError() async throws {
        let selection = FakeSelectionReader()
        selection.result = .permissionDenied
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine())

        coordinator.beginReadingSelection()
        try await waitUntil {
            if case .failed(let err) = coordinator.state { return err == .accessibilityPermissionMissing }
            return false
        }
    }

    func testEmptyNormalizedTextFails() async throws {
        let selection = FakeSelectionReader()
        selection.result = .text("   \n\u{200B}  ", source: .accessibility)
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine())

        coordinator.beginReadingSelection()
        try await waitUntil {
            if case .failed(let err) = coordinator.state { return err == .noSelectionFound }
            return false
        }
    }

    func testAvailabilityGatePermission() {
        let coordinator = makeCoordinator(engine: GatedEngine())
        coordinator.availabilityCheck = { .permissionRequired }
        coordinator.refreshAvailability()
        XCTAssertEqual(coordinator.state, .permissionRequired)
        // beginReading must refuse to start.
        coordinator.beginReadingSelection()
        XCTAssertEqual(coordinator.state, .permissionRequired)
    }

    func testUnchangedAvailabilityPreservesReadingErrorUntilRetry() async throws {
        let selection = FakeSelectionReader()
        selection.result = .noSelection
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine(chunkCount: 1))
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .failed(.noSelectionFound) }

        // Model download progress invokes this same refresh without changing readiness.
        for _ in 0..<3 {
            coordinator.refreshAvailability()
            XCTAssertEqual(coordinator.state, .failed(.noSelectionFound))
        }

        selection.result = .text("Try reading again.", source: .accessibility)
        coordinator.beginReadingSelection()
        XCTAssertTrue(coordinator.state.isBusy)
        try await waitUntil { coordinator.state == .idle }
    }

    func testAvailabilityChangeReplacesReadingError() async throws {
        let selection = FakeSelectionReader()
        selection.result = .noSelection
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine())
        var gate: SpeechState?
        coordinator.availabilityCheck = { gate }
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .failed(.noSelectionFound) }

        gate = .modelRequired
        coordinator.refreshAvailability()
        XCTAssertEqual(coordinator.state, .modelRequired)
        gate = nil
        coordinator.refreshAvailability()
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testExplicitModelSelectionCanClearReadingError() async throws {
        let selection = FakeSelectionReader()
        selection.result = .noSelection
        let coordinator = makeCoordinator(selection: selection, engine: GatedEngine())
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .failed(.noSelectionFound) }
        coordinator.refreshAvailability(clearFailure: true)
        XCTAssertEqual(coordinator.state, .idle)
    }

    func testPreviewErrorSurvivesUnchangedSelectionPermission() async throws {
        let coordinator = makeCoordinator(engine: GatedEngine(chunkCount: 0))
        coordinator.availabilityCheck = { .permissionRequired }
        coordinator.speakSample("The model produces no audio for this preview.")
        let expected = SpeechState.failed(.synthesisFailed)
        try await waitUntil { coordinator.state == expected }
        coordinator.refreshAvailability()
        XCTAssertEqual(coordinator.state, expected)
    }

    func testEnginePrepareReusedAcrossReads() async throws {
        let engine = GatedEngine(chunkCount: 1, chunkDelay: .zero)
        let coordinator = makeCoordinator(engine: engine)

        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .idle && !coordinator.state.isBusy }
        coordinator.beginReadingSelection()
        try await waitUntil { coordinator.state == .idle }

        let prepares = await engine.prepareCount
        XCTAssertEqual(prepares, 2, "prepare called per read; engine itself deduplicates real work")
    }
}

@MainActor
final class VoiceAvailabilityTests: XCTestCase {
    func testLookupMatchesCatalogAcrossFileChanges() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let store = ModelStore(rootDirectory: root)
        for model in [ModelManifest.kokoro, ModelManifest.pocket] {
            let directory = store.directory(for: model)
            let catalog = directory.appendingPathComponent(try XCTUnwrap(model.voiceCatalog.directory))
            try files.createDirectory(at: catalog, withIntermediateDirectories: true)
            for path in ["config.json", "tokenizer.json", "model.safetensors"] {
                try Data("{}".utf8).write(to: directory.appendingPathComponent(path))
            }
            let voice = catalog.appendingPathComponent("demo.v2.safetensors")
            try Data([1]).write(to: voice)
            try Data([1]).write(to: catalog.appendingPathComponent("other.SAFETENSORS"))
            try files.createSymbolicLink(at: catalog.appendingPathComponent("alias.safetensors"),
                                         withDestinationURL: voice)
            store.refreshAllStates()
            XCTAssertEqual(store.state(for: model), .downloaded)

            func check(_ present: Bool) {
                let names = store.availableVoices(for: model)
                for id in ["demo.v2", "alias", "DEMO.v2", "../model", "other", ""] {
                    let available = store.availability(for: model, voice: id) == nil
                    XCTAssertEqual(available, names.contains(id), id)
                    XCTAssertEqual(available, present && ["demo.v2", "alias"].contains(id), id)
                }
            }

            check(true)
            try Data().write(to: voice)
            check(false)
            XCTAssertEqual(store.availability(for: model, voice: "demo.v2"), .modelRequired)
            let fallback = catalog.appendingPathComponent("alternate.safetensors")
            try Data([1]).write(to: fallback)
            XCTAssertEqual(store.availability(for: model, voice: "demo.v2"), .voiceRequired)
            try files.removeItem(at: fallback)
            try files.removeItem(at: voice)
            check(false)
            try Data([1]).write(to: voice)
            check(true)
        }
    }
}
