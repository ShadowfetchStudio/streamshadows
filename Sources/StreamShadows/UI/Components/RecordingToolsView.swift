import SwiftUI

struct ReplayClipMenu: View {
    @ObservedObject var model: StreamViewModel
    let buffered: Int

    var body: some View {
        ForEach([10, 15, 30, 60, 90].filter { $0 < model.replaySeconds }, id: \.self) { duration in
            Button("Last \(duration) Seconds") { model.saveReplay(last: duration) }
                .disabled(duration > buffered || model.replayStopping || model.replaySaving)
        }
        Divider()
        Text("Clips start at the preceding keyframe.")
    }
}

struct StudioSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(StudioStyle.accentInk)
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(StudioStyle.border, lineWidth: 1).allowsHitTesting(false) }
    }
}

struct RecordingToolsView: View {
    @ObservedObject var model: StreamViewModel
    @State private var start: Date
    @State private var end: Date
    @State private var stopMinutes = 30

    init(model: StreamViewModel, now: Date = .now) {
        self.model = model
        let first = Calendar.current.dateInterval(of: .minute, for: now)?.end ?? now
        _start = State(initialValue: first.addingTimeInterval(4 * 60))
        _end = State(initialValue: first.addingTimeInterval(64 * 60))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                replay
                schedule
                storage
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var replay: some View {
        StudioSection(title: "Instant Replay", icon: "gobackward") {
            HStack {
                if model.replayActive {
                    Text("\(model.replaySeconds)s buffer").font(.callout.monospacedDigit())
                } else {
                    Picker("Length", selection: $model.replaySeconds) {
                        ForEach([30, 60, 90, 120], id: \.self) { Text("\($0)s").tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 235)
                }
                Spacer()
                Button(model.replayStopping ? "Stopping…" : model.replayActive ? "Stop Buffer" : "Start Buffer",
                       action: model.toggleReplay)
                    .disabled(model.replayStopping || (!model.replayActive && model.detectedFFmpegPath == nil))
                if model.replayActive {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let buffered = model.replayBufferedSeconds
                        HStack {
                            Button(model.replaySaving ? "Saving…" : "Save \(buffered)s", action: model.saveReplay)
                                .monospacedDigit()
                                .buttonStyle(.borderedProminent).tint(StudioStyle.startButton)
                                .disabled(buffered < 1 || model.replaySaving || model.replayStopping)
                                .help("Save the whole replay (⌘⇧S)")
                            Menu("Shorter Clip") { ReplayClipMenu(model: model, buffered: buffered) }
                                .fixedSize()
                                .disabled(buffered < 10 || model.replaySaving || model.replayStopping)
                        }
                    }
                }
            }
            if model.replayActive {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = model.replayBufferedSeconds
                    ProgressView(value: Double(min(seconds, model.replaySeconds)), total: Double(model.replaySeconds))
                        .tint(StudioStyle.accentInk).accessibilityLabel("Replay buffer")
                        .accessibilityValue("\(seconds) seconds")
                }
            }
            Text(model.replayActive ? "Save the full buffer with ⌘⇧S or choose a shorter MP4. Clips include the preceding keyframe." :
                    "Keeps recent video and mixed audio in memory using a separate encoder. Use ⌘⇧S to save an MP4.")
                .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
        }
    }

    private var schedule: some View {
        let autoStop = model.schedule?.running ?? (model.recordingState.isRecording || model.recordingState.isPaused)
        return StudioSection(title: autoStop ? "Automatic Stop" : "One-time Schedule", icon: "calendar.badge.clock") {
            if let schedule = model.schedule {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        if !schedule.running {
                            Text("Starts \(schedule.start.formatted())")
                        }
                        Text("Stops \(schedule.end.formatted())")
                    }.monospacedDigit()
                    Spacer()
                    Button(schedule.running ? "Cancel Automatic Stop" : "Cancel Schedule", action: model.cancelSchedule)
                }
            } else if model.recordingState.isRecording || model.recordingState.isPaused {
                HStack {
                    Picker("Stop after", selection: $stopMinutes) {
                        ForEach([5, 10, 15, 30, 60, 90, 120], id: \.self) { Text("\($0) minutes").tag($0) }
                    }.fixedSize()
                    Spacer()
                    Button("Set Automatic Stop") { model.stopCurrentRecording(afterMinutes: stopMinutes) }
                }
                Text("The timer keeps running when you pause. Streaming and replay continue.")
                    .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            } else {
                HStack {
                    DatePicker("Start", selection: Binding(get: { start }, set: { date in
                        let duration = max(60, end.timeIntervalSince(start))
                        start = date
                        end = date.addingTimeInterval(duration)
                    }))
                    Spacer()
                    DatePicker("End", selection: $end)
                }
                HStack(spacing: 8) {
                    ForEach([15, 30, 60, 120], id: \.self) { minutes in
                        Button("\(minutes) min") { end = start.addingTimeInterval(Double(minutes * 60)) }
                            .controlSize(.small)
                    }
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { time in
                        Button("Schedule Recording") { model.armSchedule(start: start, end: end) }
                            .disabled(start <= time.date || end <= start || model.detectedFFmpegPath == nil)
                    }
                }
                Text("Keep the app open. Recording uses the current sources and default folder without a save dialog or countdown.")
                    .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
            }
        }
    }

    private var storage: some View {
        StudioSection(title: "Storage", icon: "internaldrive") {
            HStack {
                Stepper("Warn below \(model.lowStorageGB) GB", value: $model.lowStorageGB, in: 1...100).fixedSize()
                Spacer()
                Button("Recording Settings…") { model.openOutput(.recording) }
                Button("Library") { model.studioTool = .library }
            }
            Text(model.recordingCapacity.isEmpty ? "Recording stops automatically before space runs out. Streaming continues." :
                    model.recordingCapacity).font(.callout.monospacedDigit()).foregroundStyle(StudioStyle.secondaryInk)
        }
    }
}
