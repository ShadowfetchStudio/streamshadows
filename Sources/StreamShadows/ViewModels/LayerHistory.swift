import Foundation

/// Local to one open editor. Never restore a different scene or a removed
/// browser layer. Its Keychain item may have been discarded with the last copy.
struct LayerHistory {
    struct Artwork: Equatable {
        var sceneID: String?
        var layers: [StudioLayer]
        var background: SlateBackground
        fileprivate var widgets: Set<UUID> { Set(layers.lazy.filter { $0.kind == .browser }.map(\.id)) }
    }

    private var earlier: [Artwork] = []
    private var later: [Artwork] = []
    private var current: Artwork?
    private var editing = false
    private var grouped = false
    var canUndo: Bool { !editing && !earlier.isEmpty }
    var canRedo: Bool { !editing && !later.isEmpty }

    mutating func record(_ value: Artwork) {
        guard current != value else { return }
        guard let previous = current, previous.sceneID == value.sceneID, previous.widgets == value.widgets else {
            self = LayerHistory()
            current = value
            return
        }
        // One undo entry per pointer gesture, regardless of the number of updates.
        if !grouped {
            earlier.append(previous)
            if earlier.count > 50 { earlier.removeFirst() }
        }
        grouped = editing
        later.removeAll()
        current = value
    }

    mutating func editingChanged(_ active: Bool, at value: Artwork) {
        record(value)
        editing = active
        grouped = false
        if !active && earlier.last == value { earlier.removeLast() }
    }

    mutating func step(back: Bool, from displayed: Artwork) -> Artwork? {
        guard !editing, current == displayed else { return nil }
        if back {
            guard let target = earlier.popLast() else { return nil }
            later.append(displayed)
            current = target
        } else {
            guard let target = later.popLast() else { return nil }
            earlier.append(displayed)
            current = target
        }
        return current
    }
}

extension StudioLayer {
    func duplicate() -> Self? {
        guard kind != .browser else { return nil }
        var copy = self
        copy.id = UUID()
        copy.x += x > 0.94 ? -0.06 : 0.06
        copy.y += y > 0.94 ? -0.06 : 0.06
        return copy
    }
}
