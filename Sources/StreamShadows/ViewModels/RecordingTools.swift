import Foundation

struct RecordingSchedule: Equatable {
    let start: Date
    let end: Date
    var running = false

    enum Action { case wait, start, missed, stop }

    func action(now: Date) -> Action {
        if running { return now >= end ? .stop : .wait }
        if now >= end { return .missed }
        return now >= start ? .start : .wait
    }
}

extension StreamViewModel {
    func toggleReplay() {
        guard !shuttingDown, !replayStopping else { return }
        if replayActive {
            replayStopping = true
            replayEncoder.stop()
        } else {
            if let issue = captureSetupIssue { statusBanner = issue; return }
            let buffer = ReplayBuffer(seconds: replaySeconds)
            replayEncoder.onTerminated = { [weak self] _, error in
                Task { @MainActor in
                    guard let self else { return }
                    self.replayBuffer = nil
                    self.replayStopping = false
                    self.replayActive = false
                    if error != nil { self.statusBanner = "Replay stopped unexpectedly. Check the encoder and available resources." }
                    self.refreshOutputState()
                }
            }
            do {
                try replayEncoder.startReplay(preset: qualityPreset, encoder: encoderPreference,
                                              customFFmpegPath: customFFmpegPath) { packet, header in
                    buffer.append(packet, preamble: header)
                }
                replayBuffer = buffer
                replayActive = true
                refreshOutputState()
            } catch { statusBanner = error.localizedDescription }
        }
    }

    func refreshOutputState() {
        updateCompositorConfig()
        pushAudioMixerSettings()
        updateSleepAssertion()
    }

    var replayBufferedSeconds: Int {
        replayBuffer?.snapshot().duration ?? 0
    }

    func saveReplay() { saveReplay(last: nil) }

    func saveReplay(last seconds: Int?) {
        guard !shuttingDown, !replaySaving, !replayStopping, let buffer = replayBuffer?.snapshot(),
              let binary = detectedFFmpegPath else { return }
        let clip = seconds.map { buffer.last(seconds: $0) } ?? buffer
        guard clip.duration >= 1 else {
            statusBanner = ReplayBuffer.ReplayError.warmingUp.localizedDescription
            return
        }
        let folder = recordingsFolder
        let id = UUID()
        replaySaveURL = ReplayBuffer.Clip.stagingURL(in: folder, id: id)
        let cancellation = CommandCancellation()
        take.replaySaveCancellation = cancellation
        replaySaving = true
        replaySaveTask = Task {
            defer {
                take.replaySaveCancellation = nil
                replaySaving = false
                replaySaveTask = nil
                replaySaveURL = nil
                updateSleepAssertion()
            }
            do {
                let url = try await Task.detached(priority: .utility) {
                    try clip.save(in: folder, binary: binary, id: id, cancel: cancellation)
                }.value
                lastRecordingURL = url
                statusBanner = "Saved \(clip.duration) seconds of replay to \(url.lastPathComponent)."
            } catch { statusBanner = error.localizedDescription }
        }
    }

    var recordingsFolder: URL { URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true) }

    func libraryItems() async throws -> [RecordingItem] {
        let folder = recordingsFolder
        let recorder = self.recorder
        let saving = replaySaveURL
        let items = try await Task.detached(priority: .utility) {
            try RecordingLibrary.scan(folder, excluding: recorder.inProgressURL)
        }.value
        // An alias or symlink can give the same folder two different URLs.
        // A staging filename contains an app-generated UUID.
        let active = [recorder.inProgressURL, saving, replaySaveURL].compactMap { $0?.lastPathComponent }
        return items.filter { !active.contains($0.url.lastPathComponent) }
    }

    func findInterruptedRecordings() async {
        let handled = Set(defaults.stringArray(forKey: "recoveredTakes") ?? [])
        if let items = try? await libraryItems(),
           items.contains(where: { $0.partial && !handled.contains($0.fingerprint) }) {
            statusBanner = "An interrupted recording was found. Open Studio → Library to recover a copy."
            if studioTool == nil && !isEncodingActive { studioTool = .library }
        }
    }

    private func stillSaving(_ item: RecordingItem) -> Bool {
        let id = item.url.lastPathComponent
        return recorder.inProgressURL?.lastPathComponent == id || replaySaveURL?.lastPathComponent == id
    }

    func recoveryRestriction(for item: RecordingItem) -> String? {
        if recovering { return "Finish or cancel the current recovery first." }
        if shuttingDown { return "StreamShadows is closing." }
        if take.trashingPartialIDs.contains(item.url.lastPathComponent) { return "Moving this take to the Trash." }
        if stillSaving(item) { return "Wait for this take to finish saving." }
        if detectedFFmpegPath == nil { return "Choose FFmpeg in Output → FFmpeg Engine to recover this take." }
        return nil
    }

    func trashRestriction(for item: RecordingItem) -> String? {
        if shuttingDown { return "StreamShadows is closing." }
        if stillSaving(item) { return "Wait for this take to finish saving." }
        if item.partial {
            if take.recoveringPartialID == item.url.lastPathComponent {
                return "Finish or cancel recovery before moving the original to the Trash."
            }
            if take.trashingPartialIDs.contains(item.url.lastPathComponent) { return "Moving this take to the Trash." }
        }
        return nil
    }

    func recoverRecording(_ item: RecordingItem) async {
        guard item.partial, recoveryRestriction(for: item) == nil, let ffmpeg = detectedFFmpegPath else { return }
        take.recoveringPartialID = item.url.lastPathComponent
        recovering = true
        updateSleepAssertion()
        let cancellation = CommandCancellation()
        recoveryCancellation = cancellation
        let task = Task {
            defer {
                take.recoveringPartialID = nil
                recoveryCancellation = nil
                recoveryTask = nil
                recovering = false
                updateSleepAssertion()
            }
            do {
                let url = try await Task.detached(priority: .utility) {
                    try RecordingLibrary.recover(item, ffmpeg: ffmpeg, cancel: cancellation)
                }.value
                lastRecordingURL = url
                var handled = defaults.stringArray(forKey: "recoveredTakes") ?? []
                handled.append(item.fingerprint)
                defaults.set(Array(handled.suffix(256)), forKey: "recoveredTakes")
                statusBanner = "Recovered \(url.lastPathComponent). The original is unchanged."
            } catch is CancellationError {
                statusBanner = "Recovery canceled. The original is unchanged."
            } catch {
                statusBanner = "Recovery failed. The original is unchanged. \(error.localizedDescription)"
            }
        }
        recoveryTask = task
        await task.value
    }

    /// Move a Library item to the Trash. The take being recorded or saved is never touched.
    func trashRecording(_ item: RecordingItem,
                        using move: @escaping RecordingLibrary.TrashMover = RecordingLibrary.systemTrash) async throws {
        guard trashRestriction(for: item) == nil else { throw RecordingLibrary.RecoveryError.changed }
        if item.partial { take.trashingPartialIDs.insert(item.url.lastPathComponent) }
        defer { if item.partial { take.trashingPartialIDs.remove(item.url.lastPathComponent) } }
        let tracked = lastRecordingURL
        let removedLast = try await Task.detached(priority: .utility) {
            // Resolve aliases before moving the file, off the main actor. The last take
            // can be in a different folder with exactly the same filename.
            let matches = tracked?.resolvingSymlinksInPath() == item.url.resolvingSymlinksInPath()
            try RecordingLibrary.moveToTrash(item, using: move)
            return matches
        }.value
        if removedLast && lastRecordingURL == tracked { lastRecordingURL = nil }
    }

    /// Stop a running recovery. The original take is never modified, so this is always safe.
    func cancelRecovery() {
        recoveryCancellation?.cancel()
    }

    func armSchedule(start: Date, end: Date) {
        guard !shuttingDown, schedule == nil else { return }
        guard start > Date(), end > start else {
            statusBanner = "Choose a future start time and an end time after it."
            return
        }
        schedule = RecordingSchedule(start: start, end: end)
        startScheduleTimer()
    }

    func stopCurrentRecording(afterMinutes minutes: Int, now: Date = .now) {
        guard !shuttingDown, schedule == nil, recordingState.isRecording || recordingState.isPaused,
              (1...1440).contains(minutes) else { return }
        schedule = RecordingSchedule(start: now, end: now.addingTimeInterval(TimeInterval(minutes * 60)), running: true)
        startScheduleTimer()
    }

    private func startScheduleTimer() {
        updateSleepAssertion()
        scheduleTask = Task { [weak self] in
            while !Task.isCancelled, self?.schedule != nil {
                self?.checkSchedule(at: Date())
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func checkSchedule(at date: Date) {
        guard let scheduled = schedule else { return }
        switch scheduled.action(now: date) {
        case .wait: break
        case .missed:
            statusBanner = "Scheduled recording missed its time window."
            cancelSchedule()
        case .start:
            guard canStartRecording else {
                statusBanner = "Scheduled recording skipped. \(recordingState.isActive ? "A recording is already active." : captureSetupIssue ?? "Check FFmpeg.")"
                cancelSchedule()
                return
            }
            beginRecordingImmediately(to: .automatic(in: recordingsFolder, format: recordingFormat))
            if recordingState.isRecording { schedule?.running = true } else { cancelSchedule() }
        case .stop:
            cancelSchedule()
            if recordingState.isRecording || recordingState.isPaused { stopRecording() }
        }
    }

    func cancelSchedule() {
        scheduleTask?.cancel()
        scheduleTask = nil
        schedule = nil
        updateSleepAssertion()
    }
}
