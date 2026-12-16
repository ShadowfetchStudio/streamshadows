import SwiftUI

/// Keep urgent messages above the preview without stacking enough banners to
/// push the mixer or recovery controls out of a compact window.
struct StudioNotice: Identifiable, Equatable {
    enum Kind: String { case stream = "Stream", recording = "Recording", update = "Studio" }
    let id: Kind
    let message: String
    var isError: Bool { id != .update }
}

extension StreamViewModel {
    var studioNotices: [StudioNotice] {
        var items: [StudioNotice] = []
        if case .error(let text) = streamState { items.append(.init(id: .stream, message: text)) }
        if case .error(let text) = recordingState { items.append(.init(id: .recording, message: text)) }
        if let statusBanner { items.append(.init(id: .update, message: statusBanner)) }
        return items
    }

    func dismiss(_ notice: StudioNotice) {
        guard studioNotices.contains(notice) else { return }
        switch notice.id {
        case .stream: dismissStreamError()
        case .recording: dismissRecordingError()
        case .update: dismissStatusBanner()
        }
    }
}

struct StudioNotices: View {
    @ObservedObject var model: StreamViewModel
    @State private var showingAll = false

    var body: some View {
        let messages = model.studioNotices
        if let first = messages.first {
            HStack(spacing: 9) {
                icon(first)
                Text(first.message)
                    .font(.callout)
                    .lineLimit(messages.count > 1 ? 2 : 3)
                    .help(first.message)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if messages.count > 1 {
                    Button("View All (\(messages.count))") { showingAll = true }
                        .fixedSize().controlSize(.small)
                        .accessibilityLabel("Review \(messages.count) studio messages")
                        .popover(isPresented: $showingAll) { details(messages) }
                }
                dismissButton(first)
            }
            .padding(9)
            .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(first.isError ? StudioStyle.dangerInk.opacity(0.6) : StudioStyle.border)
                    .allowsHitTesting(false)
            }
            .padding(.top, 6)
            .onChange(of: messages.count) { if messages.count < 2 { showingAll = false } }
        }
    }

    private func details(_ messages: [StudioNotice]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(messages) { message in
                    if message.id != messages.first?.id { Divider() }
                    HStack(alignment: .top, spacing: 10) {
                        icon(message)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(message.id.rawValue).font(.headline)
                            Text(message.message).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        dismissButton(message)
                    }
                }
            }.padding(16)
        }
        .frame(width: 395, height: 310)
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Studio messages")
    }

    private func icon(_ message: StudioNotice) -> some View {
        Image(systemName: message.isError ? "exclamationmark.octagon.fill" : "info.circle.fill")
            .foregroundStyle(message.isError ? StudioStyle.dangerInk : StudioStyle.accentInk)
            .accessibilityLabel(message.isError ? "\(message.id.rawValue) error" : "Studio update")
    }

    private func dismissButton(_ message: StudioNotice) -> some View {
        Button { model.dismiss(message) } label: {
            Image(systemName: "xmark").frame(width: 21, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss \(message.id.rawValue.lowercased()) message")
    }
}
