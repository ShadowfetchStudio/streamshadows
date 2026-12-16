import SwiftUI
import AppKit

struct QuickActionsPanel: View {
    @ObservedObject var model: StreamViewModel
    @State private var query = ""
    @State private var selection = 0
    @State private var hovered: QuickAction.Action?

    var body: some View {
        let actions = QuickAction.matches(query, in: model.quickActions)
        ZStack {
            Color.black.opacity(0.33).contentShape(Rectangle()).onTapGesture { model.showsCommands = false }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(StudioStyle.secondaryInk)
                        .accessibilityHidden(true)
                    // AppKit can deliver Return in the same turn as a paste.
                    // Resolve commands from the field editor, even before a redraw.
                    ActionSearchField(query: Binding(get: { query }, set: { text in
                        query = text
                        selection = 0
                        hovered = nil
                    }), move: { step, text in
                        let count = QuickAction.matches(text, in: model.quickActions).count
                        guard count > 0 else { return }
                        selection = (selection + step + count) % count
                    }, run: { text in
                        let current = QuickAction.matches(text, in: model.quickActions)
                        guard current.indices.contains(selection) else { return }
                        model.runQuickAction(current[selection].id)
                    }, cancel: { model.showsCommands = false })
                    .frame(height: 32)
                    Button { model.showsCommands = false } label: { KeyCap(text: "esc") }
                        .buttonStyle(.plain).help("Close Quick Actions")
                        .accessibilityLabel("Close Quick Actions")
                }
                .padding(.horizontal, 18).frame(height: 62)
                Divider()
                if actions.isEmpty {
                    ContentUnavailableView("No Matching Actions", systemImage: "magnifyingglass",
                                           description: Text("Search for a scene, a setting, or a tool like Replay."))
                        .frame(height: 330)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(actions.enumerated()), id: \.element.id) { index, item in
                                    // Keep accessibility and scroll identity attached to the
                                    // command even when filtering replaces the first row.
                                    row(item, selected: selection == index).id(item.id)
                                }
                            }.padding(9)
                        }
                        .frame(height: 330)
                        .onChange(of: selection) {
                            if actions.indices.contains(selection) { proxy.scrollTo(actions[selection].id) }
                        }
                        .onChange(of: query) {
                            if let first = actions.first { proxy.scrollTo(first.id, anchor: .top) }
                        }
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Text(actions.count == 1 ? "1 action" : "\(actions.count) actions")
                        .foregroundStyle(StudioStyle.secondaryInk)
                    Spacer()
                    KeyCap(text: "↑ ↓")
                    Text("Navigate")
                    KeyCap(text: "↩")
                    Text("Run")
                }.font(.callout).padding(.horizontal, 18).frame(height: 42)
            }
            .frame(width: 540)
            .modifier(ControlSurface(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
            .background(StudioStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Quick Actions")
            .accessibilityAddTraits(.isModal)
        }
        .onChange(of: actions.count) { if !actions.indices.contains(selection) { selection = 0 } }
        .onExitCommand { model.showsCommands = false }
    }

    private func row(_ item: QuickAction, selected: Bool) -> some View {
        Button { model.runQuickAction(item.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol).font(.title3.weight(.medium))
                    .foregroundStyle(selected ? StudioStyle.accentInk : StudioStyle.secondaryInk).frame(width: 25)
                Text(item.title).font(.body.weight(.medium)).lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "return").foregroundStyle(StudioStyle.secondaryInk).accessibilityHidden(true)
                }
                Text(item.group).font(.callout).foregroundStyle(StudioStyle.secondaryInk).fixedSize()
                if let shortcut = item.shortcut { KeyCap(text: shortcut) }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(selected ? StudioStyle.accent.opacity(0.17) : Color.primary.opacity(hovered == item.id ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = item.id }
            else if hovered == item.id { hovered = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(item.shortcut.map { "Shortcut \($0)" } ?? "")
        .accessibilityLabel("\(item.group), \(item.title)")
    }
}

/// Use the local AppKit field editor for navigation so arrows don't leave the
/// query and Return doesn't trigger another button in the studio.
struct ActionSearchField: NSViewRepresentable {
    @Binding var query: String
    let move: (Int, String) -> Void
    let run: (String) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.placeholderString = "Search commands and scenes"
        field.setAccessibilityLabel("Search commands and scenes")
        field.font = .systemFont(ofSize: 18)
        field.controlSize = .large
        field.focusRingType = .none
        field.isBezeled = false
        field.isBordered = false
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = false
        field.delegate = context.coordinator
        DispatchQueue.main.async { [weak field] in
            guard let field else { return }
            field.window?.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        if field.stringValue != query { field.stringValue = query }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: ActionSearchField
        init(_ owner: ActionSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            owner.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): owner.move(1, textView.string)
            case #selector(NSResponder.moveUp(_:)): owner.move(-1, textView.string)
            case #selector(NSResponder.insertNewline(_:)): owner.run(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel()
            default: return false
            }
            return true
        }
    }
}
