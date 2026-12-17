import XCTest
import Darwin
@testable import StreamShadows

extension PublisherIntegrationTests {
    func testUnsupportedSwapKeepsBothTakes() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-edit-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("prior.mkv")
        let stage = folder.appendingPathComponent("incoming.mkv")
        try Data("first".utf8).write(to: file)
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        try manager.setAttributes([.posixPermissions: 0o640, .creationDate: created], ofItemAtPath: file.path)
        let destination = try RecordingDestination.selected(file, format: .mkv)
        try Data("new".utf8).write(to: stage)
        let saved = try destination.finalize(staging: stage) { _, _ in
            try? Data("other".utf8).write(to: file)
            errno = ENOTSUP
            return -1
        }
        XCTAssertNotEqual(saved, file)
        XCTAssertEqual(try Data(contentsOf: file), Data("other".utf8))
        XCTAssertEqual(try Data(contentsOf: saved), Data("new".utf8))
        // The separate take keeps the approved file's permissions but reports its own age.
        let attributes = try manager.attributesOfItem(atPath: saved.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertGreaterThan(try XCTUnwrap(attributes[.creationDate] as? Date), created.addingTimeInterval(86_400))
    }

    /// Before round 10, `replaceItemAt` kept the approved file's metadata. The swap must too.
    func testReplacingTakeKeepsPriorPermissionsCreationDateAndTags() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-meta-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("prior.mkv")
        let stage = folder.appendingPathComponent(".streamshadows-take.mkv")
        try Data("first".utf8).write(to: file)
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        try manager.setAttributes([.posixPermissions: 0o640, .creationDate: created], ofItemAtPath: file.path)
        try (file as NSURL).setResourceValue(["Red", "Broadcast"], forKey: .tagNamesKey)
        let note = Data("synthetic note".utf8)
        XCTAssertEqual(note.withUnsafeBytes { setxattr(file.path, "com.shadowfetch.test", $0.baseAddress, note.count, 0, 0) }, 0)
        let destination = try RecordingDestination.selected(file, format: .mkv)
        try Data("new".utf8).write(to: stage)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)

        let saved = try destination.finalize(staging: stage)

        XCTAssertEqual(saved, file)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertFalse(manager.fileExists(atPath: stage.path))
        let attributes = try manager.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual(try XCTUnwrap(attributes[.creationDate] as? Date).timeIntervalSince1970,
                       created.timeIntervalSince1970, accuracy: 1)
        let tags = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.tagNamesKey]).tagNames
        XCTAssertEqual(Set(tags ?? []), ["Red", "Broadcast"])
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(file.path, "com.shadowfetch.test", &buffer, buffer.count, 0, 0)
        XCTAssertEqual(length, note.count)
        XCTAssertEqual(Data(buffer.prefix(max(0, length))), note)
    }

    func testRestoredTimestampDoesNotAuthorizeOverwritingAnotherEdit() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-edit-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let file = folder.appendingPathComponent("prior.mkv")
        let stage = folder.appendingPathComponent("incoming.mkv")
        try Data("first".utf8).write(to: file)
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        let destination = try RecordingDestination.selected(file, format: .mkv)
        Thread.sleep(forTimeInterval: 0.02)
        let handle = try FileHandle(forWritingTo: file)
        let later = Data("later".utf8)
        try handle.write(contentsOf: later)
        try handle.close()
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        try Data("recording".utf8).write(to: stage)
        XCTAssertThrowsError(try destination.finalize(staging: stage))
        XCTAssertEqual(try Data(contentsOf: file), later)
        XCTAssertTrue(manager.fileExists(atPath: stage.path))
    }

    /// A second writer saves over the approved take by rename while the recorder finalizes.
    /// Set STREAMSHADOWS_TEST_DIRECTORY to a disposable volume to run this on removable storage.
    func testConcurrentRenameDuringReplacementKeepsOtherEditAndAllowsRetry() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-rename-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let url = folder.appendingPathComponent("take.mkv")
        final class Saved: @unchecked Sendable {
            private let lock = NSLock()
            private var renamed = false
            var value: Bool { lock.withLock { renamed } }
            func set(_ flag: Bool) { lock.withLock { renamed = flag } }
        }
        let timebase: (numer: UInt64, denom: UInt64) = {
            var info = mach_timebase_info()
            mach_timebase_info(&info)
            return (UInt64(info.numer), UInt64(info.denom))
        }()
        func prepare(_ index: Int) throws -> (RecordingDestination, URL, URL, Data, Data) {
            try? manager.removeItem(at: url)
            try Data("prior \(index)".utf8).write(to: url)
            let destination = try RecordingDestination.selected(url, format: .mkv)
            let stage = folder.appendingPathComponent(".streamshadows-\(index).mkv")
            let take = Data("take \(index)".utf8), edit = Data("edit \(index)".utf8)
            try take.write(to: stage)
            let other = folder.appendingPathComponent("edit-\(index).tmp")
            try edit.write(to: other)
            return (destination, stage, other, take, edit)
        }
        func retryElsewhere(_ stage: URL, take: Data, index: Int) throws {
            let retryURL = folder.appendingPathComponent("retry-\(index).mkv")
            let retry = try RecordingDestination.selected(retryURL, format: .mkv)
            XCTAssertEqual(try retry.finalize(staging: stage), retryURL)
            XCTAssertEqual(try Data(contentsOf: retryURL), take)
            XCTAssertFalse(manager.fileExists(atPath: stage.path))
        }
        // The other editor saves before finalization: reject, then save elsewhere.
        let (first, firstStage, firstOther, firstTake, firstEdit) = try prepare(-1)
        XCTAssertEqual(rename(firstOther.path, url.path), 0)
        XCTAssertThrowsError(try first.finalize(staging: firstStage))
        XCTAssertEqual(try Data(contentsOf: url), firstEdit)
        try retryElsewhere(firstStage, take: firstTake, index: -1)
        // Calibrate the race window to this volume, then let the save land anywhere inside it.
        var elapsed: UInt64 = 0
        for index in 0..<20 {
            let (destination, stage, other, _, _) = try prepare(1_000 + index)
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try destination.finalize(staging: stage)
            elapsed += DispatchTime.now().uptimeNanoseconds - start
            try manager.removeItem(at: other)
        }
        let window = max(elapsed / 20 * 2, 20_000)
        var lost: [Int] = [], rejected = 0, replaced = 0
        for index in 0..<400 {
            let (destination, stage, other, take, edit) = try prepare(index)
            let delay = UInt64.random(in: 0...window)
            let go = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
            let saved = Saved()
            let ticks = delay * timebase.denom / timebase.numer
            let source = other.path, target = url.path
            Thread.detachNewThread {
                go.wait()
                let end = mach_absolute_time() + ticks
                while mach_absolute_time() < end {}
                saved.set(rename(source, target) == 0)
                done.signal()
            }
            go.signal()
            let result = Result { try destination.finalize(staging: stage) }
            done.wait()
            XCTAssertTrue(saved.value)
            if (try? Data(contentsOf: url)) != edit { lost.append(index) }
            switch result {
            case .success:
                replaced += 1
                XCTAssertFalse(manager.fileExists(atPath: stage.path))
            case .failure:
                rejected += 1
                XCTAssertEqual(try Data(contentsOf: stage), take)
                try retryElsewhere(stage, take: take, index: index)
            }
        }
        print("Concurrent rename: \(replaced) replaced, \(rejected) rejected, \(lost.count) edits lost")
        XCTAssertEqual(lost, [], "Finalization destroyed \(lost.count) concurrent edits (\(replaced) replaced, \(rejected) rejected)")
        let leftovers = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".streamshadows-") }
        XCTAssertEqual(leftovers, [])
    }

    func testDiskFullEncoderExitPreservesPartialAndPreviousTake() throws {
        let manager = FileManager.default
        let directory = TestStorage.root.appendingPathComponent("ss-full-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let output = directory.appendingPathComponent("take.mkv")
        let previous = Data("previous recording".utf8)
        try previous.write(to: output)
        // Exit as a media writer would after filling the destination. Never fill the host disk.
        let encoder = directory.appendingPathComponent("fixture-encoder")
        let script = """
        #!/bin/sh
        for destination do :; done
        printf partial > "$destination"
        printf 'No space left on device\n' >&2
        exit 1
        """
        try Data(script.utf8).write(to: encoder)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let recorder = LocalRecorder()
        let finished = expectation(description: "disk-full failure reported")
        recorder.onFinished = { url, status, error in
            XCTAssertNil(url)
            XCTAssertNotEqual(status, 0)
            XCTAssertTrue(error?.contains("Partial file at") == true)
            XCTAssertTrue(error?.contains("No space left") == true)
            finished.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30,
                           encoder: .softwareX264, customFFmpegPath: encoder.path)
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: output), previous)
        let staged = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".streamshadows-") }
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(staged.first)), Data("partial".utf8))
    }

    func testRecordingDestinationSizePollingSeesGrowthAndFinalizesAfterCachedZero() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-size-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let output = folder.appendingPathComponent("take.mkv")
        let encoder = folder.appendingPathComponent("fixture-encoder")
        let script = """
        #!/bin/sh
        for destination do :; done
        : > "$destination"
        while [ ! -f "$destination.start" ]; do /bin/sleep 0.02; done
        exec /bin/cat >> "$destination"
        """
        try Data(script.utf8).write(to: encoder)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let recorder = LocalRecorder()
        let finished = expectation(description: "Growing recording finalized")
        recorder.onFinished = { url, status, detail in
            XCTAssertEqual(url, output)
            XCTAssertEqual(status, 0)
            XCTAssertNil(detail)
            finished.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30,
                           encoder: .softwareX264, customFFmpegPath: encoder.path)
        defer { recorder.stopAndWait(timeout: 1) }
        let staging = try XCTUnwrap(recorder.inProgressURL)
        func waitForSize(atLeast minimum: Int64) throws -> Int64 {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                if let size = try? LocalRecorder.recordingFileSize(at: staging), size >= minimum { return size }
                Thread.sleep(forTimeInterval: 0.01)
            } while ContinuousClock.now < deadline
            XCTFail("Staging file did not grow to \(minimum) bytes")
            throw POSIXError(.ETIMEDOUT)
        }
        XCTAssertEqual(try waitForSize(atLeast: 0), 0)
        // The old studio timer primed this shared URL's resource cache with zero.
        XCTAssertEqual(try staging.resourceValues(forKeys: [.fileSizeKey]).fileSize, 0)
        try Data().write(to: staging.appendingPathExtension("start"))
        var length = try waitForSize(atLeast: 1)
        let pcm = Data(repeating: 0, count: AudioMixer.chunkFrames * 4)
        for _ in 0..<3 {
            recorder.writeAudioFrame(pcm)
            length = try waitForSize(atLeast: length + Int64(pcm.count))
        }
        recorder.stop()
        wait(for: [finished], timeout: 3)
        XCTAssertEqual(try LocalRecorder.recordingFileSize(at: output), length)
    }

    func testRecordingDestinationInspectionFailureKeepsUnexpectedStagingItem() throws {
        let manager = FileManager.default
        let folder = TestStorage.root.appendingPathComponent("ss-inspection-\(UUID())")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let output = folder.appendingPathComponent("take.mkv")
        let encoder = folder.appendingPathComponent("fixture-encoder")
        let script = """
        #!/bin/sh
        for destination do :; done
        /bin/mkdir "$destination"
        printf retained > "$destination/part"
        /bin/cat >/dev/null
        """
        try Data(script.utf8).write(to: encoder)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let recorder = LocalRecorder()
        let finished = expectation(description: "Unexpected staging entry reported")
        recorder.onFinished = { url, _, detail in
            XCTAssertNil(url)
            XCTAssertTrue(detail?.contains("Could not inspect") == true)
            finished.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30,
                           encoder: .softwareX264, customFFmpegPath: encoder.path)
        let staging = try XCTUnwrap(recorder.inProgressURL)
        recorder.stop()
        wait(for: [finished], timeout: 3)
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("part")), Data("retained".utf8))
        XCTAssertFalse(manager.fileExists(atPath: output.path))
    }

    func testRecordingDestinationCreatedDuringCapturePreservesBothFiles() throws {
        let manager = FileManager.default
        let directory = TestStorage.root.appendingPathComponent("ss-destination-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let output = directory.appendingPathComponent("take.mkv")
        let encoder = directory.appendingPathComponent("fixture-encoder")
        let script = """
        #!/bin/sh
        for destination do :; done
        /bin/cat >/dev/null
        printf new-recording > "$destination"
        """
        try Data(script.utf8).write(to: encoder)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: encoder.path)
        let recorder = LocalRecorder()
        let finished = expectation(description: "Destination conflict reports a recoverable take")
        recorder.onFinished = { url, _, detail in
            XCTAssertNil(url)
            XCTAssertTrue(detail?.contains("Recover the take") == true)
            finished.fulfill()
        }
        try recorder.start(outputURL: output, format: .mkv, preset: .p720_30,
                           encoder: .softwareX264, customFFmpegPath: encoder.path)
        let staged = try XCTUnwrap(recorder.inProgressURL)
        let otherTake = Data("another writer's take".utf8)
        try otherTake.write(to: output)
        recorder.stop()
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: output), otherTake)
        XCTAssertEqual(try Data(contentsOf: staged), Data("new-recording".utf8))
    }

    func testAutomaticRecordingResolvesCollisionsAtFinalization() throws {
        let manager = FileManager.default
        let directory = TestStorage.root.appendingPathComponent("ss-automatic-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
        let first = LocalRecorder.makeRecordingURL(in: directory, format: .mp4, date: fixedDate)
        let original = Data("existing take".utf8)
        try original.write(to: first)
        let destination = RecordingDestination.automatic(in: directory, format: .mp4, date: fixedDate)
        let staged = directory.appendingPathComponent("staging.mp4")
        let take = Data("new take".utf8)
        try take.write(to: staged)
        let saved = try destination.finalize(staging: staged)
        XCTAssertNotEqual(saved, first)
        XCTAssertEqual(saved.pathExtension, "mp4")
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertEqual(try Data(contentsOf: saved), take)
    }

    func testInvalidStagingCannotReplaceApprovedTake() throws {
        let manager = FileManager.default
        let directory = TestStorage.root.appendingPathComponent("ss-invalid-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("previous.mkv")
        let staged = directory.appendingPathComponent("incoming.mkv")
        let other = directory.appendingPathComponent("other.mkv")
        let previous = Data("previous".utf8)
        try previous.write(to: url)
        try Data("unrelated".utf8).write(to: other)
        let destination = try RecordingDestination.selected(url, format: .mkv)
        try Data().write(to: staged)
        XCTAssertThrowsError(try destination.finalize(staging: staged))
        XCTAssertEqual(try Data(contentsOf: url), previous)
        try manager.removeItem(at: staged)
        try manager.createSymbolicLink(at: staged, withDestinationURL: other)
        XCTAssertThrowsError(try destination.finalize(staging: staged))
        XCTAssertEqual(try Data(contentsOf: url), previous)
        XCTAssertEqual(try Data(contentsOf: other), Data("unrelated".utf8))
        XCTAssertThrowsError(try RecordingDestination.selected(staged, format: .mkv))
    }

    func testApprovedReplacementChecksOriginalAtFinalization() throws {
        let manager = FileManager.default
        let directory = TestStorage.root.appendingPathComponent("ss-approved-\(UUID())")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let url = directory.appendingPathComponent("take.mkv")
        let staged = directory.appendingPathComponent("staging.mkv")
        let previous = Data("approved original".utf8), edited = Data("later edit".utf8), take = Data("new take".utf8)
        try previous.write(to: url)
        let destination = try RecordingDestination.selected(url, format: .mkv)
        try edited.write(to: url, options: .atomic)
        try take.write(to: staged)
        XCTAssertThrowsError(try destination.finalize(staging: staged))
        XCTAssertEqual(try Data(contentsOf: url), edited)
        XCTAssertEqual(try Data(contentsOf: staged), take)
        // If the other item was subsequently removed, the operator's path is available again.
        try manager.removeItem(at: url)
        XCTAssertEqual(try destination.finalize(staging: staged), url)
        XCTAssertEqual(try Data(contentsOf: url), take)
        let approved = try RecordingDestination.selected(url, format: .mkv)
        try previous.write(to: staged)
        XCTAssertEqual(try approved.finalize(staging: staged), url)
        XCTAssertEqual(try Data(contentsOf: url), previous)
    }

    func testRecordingFolderConflictPreservesExistingFile() throws {
        guard RTMPStreamer.detectFFmpegPath() != nil else { throw XCTSkip("FFmpeg is required") }
        let taken = TestStorage.root.appendingPathComponent("ss-folder-\(UUID())")
        let original = Data("existing file".utf8)
        try original.write(to: taken)
        defer { try? FileManager.default.removeItem(at: taken) }
        let recorder = LocalRecorder()
        XCTAssertThrowsError(try recorder.start(outputURL: taken.appendingPathComponent("take.mkv"),
                                                format: .mkv, preset: .p720_30, encoder: .softwareX264)) {
            guard case LocalRecorderError.directoryCreationFailed = $0 else {
                return XCTFail("Expected a recording folder error, got \($0)")
            }
        }
        XCTAssertNil(recorder.inProgressURL)
        XCTAssertEqual(try Data(contentsOf: taken), original)
    }

    func testSoftwarePresetMatrix() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_STRESS"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_STRESS=1 for the software preset matrix.")
        }
        for (index, preset) in VideoQualityPreset.allCases.enumerated() {
            let format = RecordingFormat.allCases[index % RecordingFormat.allCases.count]
            try runPipeline([.youtube, .twitch, .kick, .x], preset: preset, encoder: .softwareX264,
                            format: format, seconds: 5, highQuality: true)
        }
    }

    /// Repeat realistic sessions in one long-lived process. All receivers are on loopback.
    func testEnduranceMixedMedia() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["STREAMSHADOWS_ENDURANCE_SECONDS"] else {
            throw XCTSkip("Set STREAMSHADOWS_ENDURANCE_SECONDS to 1–14400 to run the mixed-media soak.")
        }
        guard let duration = Double(value), duration.isFinite, (1...14400).contains(duration) else {
            XCTFail("STREAMSHADOWS_ENDURANCE_SECONDS must be between 1 and 14400 seconds")
            return
        }
        let sessionValue = environment["STREAMSHADOWS_ENDURANCE_SESSION_SECONDS"] ?? "55"
        guard let sessionSeconds = Double(sessionValue), sessionSeconds.isFinite,
              (4...3600).contains(sessionSeconds) else {
            XCTFail("STREAMSHADOWS_ENDURANCE_SESSION_SECONDS must be between 4 and 3600 seconds")
            return
        }
        let folder = TestStorage.root
        let start = ProcessInfo.processInfo.systemUptime
        let before = try ResourceUsage.measure()
        var cycle = 0
        while ProcessInfo.processInfo.systemUptime - start < duration {
            let remaining = duration - (ProcessInfo.processInfo.systemUptime - start)
            let seconds = min(sessionSeconds, max(4, remaining))
            // Allow 4 MiB/s across all outputs, plus room for other work on the same volume.
            let requiredBytes = (2 * 1024 + Int64(ceil(4 * seconds))) * 1024 * 1024
            let free = LocalRecorder.availableDiskSpaceBytes(for: folder) ?? 0
            guard free >= requiredBytes else {
                XCTFail("The next test session requires \(requiredBytes) bytes of free space")
                return
            }
            let format: RecordingFormat = [.mp4, .mkv, .mov][cycle % 3]
            // Drain this session's autoreleased probe buffers and pipe handles before sampling memory.
            try autoreleasepool {
                try runPipeline([.youtube, .x], preset: .p720_30, encoder: .softwareX264,
                                format: format, seconds: seconds, highQuality: cycle.isMultiple(of: 2))
            }
            cycle += 1
            let now = ProcessInfo.processInfo.systemUptime - start
            let usage = try ResourceUsage.measure()
            let cpu = 100 * (usage.cpuSeconds - before.cpuSeconds) / now
            let line = String(format: "ENDURANCE cycle=%d elapsed_s=%.2f family_cpu_pct=%.1f xctest_rss_mib=%.1f xctest_peak_mib=%.1f max_child_peak_mib=%.1f\n",
                              cycle, now, cpu, usage.currentMiB, usage.peakMiB, usage.childPeakMiB)
            FileHandle.standardOutput.write(Data(line.utf8))
        }
    }

    /// Feed known moving BGRA bars and a stereo tone through the recorder on either rendering backend.
    func testEnduranceMovingRecording() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_MOTION_BENCHMARK"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_MOTION_BENCHMARK=1 to benchmark a known moving source.")
        }
        guard let ffmpeg = RTMPStreamer.detectFFmpegPath() else { throw XCTSkip("FFmpeg is required") }
        let recording = TestStorage.root
            .appendingPathComponent("ss-motion-\(UUID()).mkv")
        defer { try? FileManager.default.removeItem(at: recording) }
        let recorder = LocalRecorder()
        let done = expectation(description: "moving recording finalized")
        recorder.onFinished = { url, _, error in
            XCTAssertNil(error)
            XCTAssertEqual(url, recording)
            done.fulfill()
        }

        let width = 1280, height = 720, fps = 30
        let pool = FrameBufferPool()
        // Every send retains its own reference. The fixture holds the initial reference until finalization.
        let patterns = (0..<8).map { phase in
            let frame = pool.acquire(byteCount: width * height * 4)
            let pixels = frame.pointer.assumingMemoryBound(to: UInt32.self)
            for y in 0..<height {
                for x in 0..<width {
                    let stripe = UInt32((x / 43 + y / 37 + phase) % 8)
                    pixels[y * width + x] = 0xff000000 | ((stripe * 31) << 16) | ((7 - stripe) * 31)
                }
            }
            return frame
        }
        defer { patterns.forEach { $0.recycle() } }
        let stereo = (0..<960).flatMap { index -> [Int16] in
            let value = Int16(12000 * sin(Double(index) * .pi / 24))
            return [value, value]
        }
        let tone = stereo.withUnsafeBytes { Data($0) }
        let before = try ResourceUsage.measure()
        let start = ProcessInfo.processInfo.systemUptime
        try recorder.start(outputURL: recording, format: .mkv, preset: .p720_30, encoder: .softwareX264)
        var videoFrames = 0, audioChunks = 0
        var nextSizePoll = 0.25
        var observedSizes: [Int64] = []
        let staging = try XCTUnwrap(recorder.inProgressURL)
        // Fixed sample counts keep both revisions' inputs identical even if the host is busy.
        while videoFrames < fps * 8 || audioChunks < 50 * 8 {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if elapsed >= nextSizePoll {
                if let bytes = try? LocalRecorder.recordingFileSize(at: staging) { observedSizes.append(bytes) }
                nextSizePoll += 0.25
            }
            if videoFrames < fps * 8, elapsed >= Double(videoFrames) / Double(fps) {
                let frame = patterns[videoFrames % patterns.count]
                frame.retain()
                recorder.writeVideoFrame(frame)
                videoFrames += 1
            }
            if audioChunks < 50 * 8, elapsed >= Double(audioChunks) / 50 {
                recorder.writeAudioFrame(tone)
                audioChunks += 1
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        recorder.stop()
        wait(for: [done], timeout: 10)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let after = try ResourceUsage.measure()
        let outputSize = try XCTUnwrap(recording.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThanOrEqual(recorder.droppedVideoFrames, 2)
        XCTAssertGreaterThan(Set(observedSizes).count, 1, "The studio size meter must observe the growing FFmpeg recording")
        XCTAssertEqual(observedSizes, observedSizes.sorted())
        print("RECORDING_SIZE polls=\(observedSizes.count) distinct=\(Set(observedSizes).count) final=\(outputSize)")

        func decode(_ arguments: [String]) throws -> Data {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-v", "error", "-i", recording.path] + arguments + ["pipe:1"]
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return bytes
        }
        let stride = 16 * 9
        let video = try decode(["-an", "-vf", "fps=4,scale=16:9", "-pix_fmt", "gray", "-f", "rawvideo"])
        XCTAssertEqual(video.count % stride, 0)
        let frames = video.count / stride
        let distinct = Set((0..<frames).map { Data(video[$0 * stride..<($0 + 1) * stride]) }).count
        XCTAssertGreaterThanOrEqual(frames, 31)
        XCTAssertGreaterThanOrEqual(distinct, 4)
        let audio = try decode(["-vn", "-ar", "8000", "-ac", "1", "-f", "s16le"])
        let samples = audio.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertGreaterThanOrEqual(samples.count, 8_000 * 7)
        let rms = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, samples.count)))
        XCTAssertGreaterThan(rms, 2_000)
        let cpu = 100 * (after.cpuSeconds - before.cpuSeconds) / elapsed
        print(String(format: "MOTION elapsed_s=%.2f family_cpu_pct=%.1f xctest_rss_mib=%.1f bytes=%d drops=%d decoded_frames=%d distinct=%d audio_rms=%.0f",
                     elapsed, cpu, after.currentMiB, outputSize, recorder.droppedVideoFrames, frames, distinct, rms))
    }

    func testMutedOfflineMixerCost() throws {
        guard ProcessInfo.processInfo.environment["STREAMSHADOWS_MOTION_BENCHMARK"] == "1" else {
            throw XCTSkip("Set STREAMSHADOWS_MOTION_BENCHMARK=1 to sample the muted offline mixer.")
        }
        let mixer = AudioMixer()
        var settings = AudioMixerSettings()
        settings.systemAudioMuted = true
        settings.micAudioMuted = true
        mixer.updateSettings(settings)
        mixer.onMixedPCMFrame = { _ in XCTFail("An offline mixer should not emit encoder PCM") }
        let before = try ResourceUsage.measure()
        let start = ProcessInfo.processInfo.systemUptime
        mixer.start()
        Thread.sleep(forTimeInterval: 8)
        mixer.stop()
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let after = try ResourceUsage.measure()
        print(String(format: "MUTED_OFFLINE elapsed_s=%.2f cpu_ms=%.2f",
                     elapsed, 1000 * (after.cpuSeconds - before.cpuSeconds)))
    }
}

private struct ResourceUsage {
    let cpuSeconds: Double
    let currentMiB: Double
    let peakMiB: Double
    let childPeakMiB: Double

    static func measure() throws -> Self {
        var current = rusage()
        var children = rusage()
        guard getrusage(RUSAGE_SELF, &current) == 0,
              getrusage(RUSAGE_CHILDREN, &children) == 0 else {
            throw POSIXError(.EIO)
        }
        var task = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: task) / MemoryLayout<natural_t>.stride)
        let info = withUnsafeMutablePointer(to: &task) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard info == KERN_SUCCESS else { throw POSIXError(.EIO) }
        let cpu = [current.ru_utime, current.ru_stime, children.ru_utime, children.ru_stime]
            .reduce(0.0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000 }
        let mib = 1024.0 * 1024.0
        return Self(cpuSeconds: cpu, currentMiB: Double(task.resident_size) / mib,
                    peakMiB: Double(current.ru_maxrss) / mib, childPeakMiB: Double(children.ru_maxrss) / mib)
    }
}
