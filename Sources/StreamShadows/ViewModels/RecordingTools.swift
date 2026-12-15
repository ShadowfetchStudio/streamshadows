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
