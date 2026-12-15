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

    func saveReplay() {
        guard !shuttingDown, !replaySaving, !replayStopping, let clip = replayBuffer?.snapshot(),
              let binary = detectedFFmpegPath else { return }
        let folder = recordingsFolder
        replaySaving = true
        replaySaveTask = Task {
            defer { replaySaving = false; replaySaveTask = nil; updateSleepAssertion() }
            do {
                let url = try await Task.detached(priority: .utility) { try clip.save(in: folder, binary: binary) }.value
                lastRecordingURL = url
                statusBanner = "Saved \(clip.duration) seconds of replay to \(url.lastPathComponent)."
            } catch { statusBanner = error.localizedDescription }
        }
    }

    var recordingsFolder: URL { URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true) }

    func libraryItems() async throws -> [RecordingItem] {
        let folder = recordingsFolder
        let recorder = self.recorder
        return try await Task.detached(priority: .utility) {
            let items = try RecordingLibrary.scan(folder, excluding: recorder.inProgressURL)
            return items.filter { $0.url != recorder.inProgressURL }
        }.value
    }

    func findInterruptedRecordings() async {
        let handled = Set(defaults.stringArray(forKey: "recoveredTakes") ?? [])
        if let items = try? await libraryItems(),
           items.contains(where: { $0.partial && !handled.contains($0.fingerprint) }) {
            statusBanner = "An interrupted recording was found. Open Studio → Library to recover a copy."
            if studioTool == nil && !isEncodingActive { studioTool = .library }
        }
    }

    func recoverRecording(_ item: RecordingItem) async {
        guard !recovering, !shuttingDown, let ffmpeg = detectedFFmpegPath, item.url != recorder.inProgressURL else { return }
        recovering = true
        let task = Task {
            defer { recovering = false }
            do {
                let url = try await Task.detached(priority: .utility) {
                    try RecordingLibrary.recover(item, ffmpeg: ffmpeg)
                }.value
                lastRecordingURL = url
                var handled = defaults.stringArray(forKey: "recoveredTakes") ?? []
                handled.append(item.fingerprint)
                defaults.set(Array(handled.suffix(256)), forKey: "recoveredTakes")
                statusBanner = "Recovered \(url.lastPathComponent). The original is unchanged."
            } catch {
                statusBanner = "Recovery failed. The original is unchanged. \(error.localizedDescription)"
            }
        }
        recoveryTask = task
        await task.value
        recoveryTask = nil
    }

    func armSchedule(start: Date, end: Date) {
        guard !shuttingDown, schedule == nil, start > Date(), end > start else { return }
        schedule = RecordingSchedule(start: start, end: end)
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
