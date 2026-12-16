import Security
import XCTest
@testable import StreamShadows

final class SettingsDiscoveryTests: XCTestCase {
    @MainActor
    func testShortcutSearchMatchesCategoryActionAndChord() {
        let shortcuts = ShortcutsSettingsPane.matching("").flatMap(\.rows)
        XCTAssertEqual(Set(shortcuts.map(\.0)).count, 21)
        XCTAssertEqual(ShortcutsSettingsPane.matching("library rename").first?.rows.first?.1, "Return")
        XCTAssertEqual(ShortcutsSettingsPane.matching("  ⌘⇧L ").first?.rows.first?.0, "Go Live or Stop Stream")
        XCTAssertTrue(ShortcutsSettingsPane.matching("unknown command").isEmpty)
    }

    private struct EmptyKeys: StreamKeyStorage {
        func loadStreamKey(for platform: StreamingPlatform) -> String { "" }
        func saveStreamKey(_ key: String, for platform: StreamingPlatform) -> OSStatus { errSecSuccess }
    }

    @MainActor
    private func withStudio(_ body: (StreamViewModel) throws -> Void) throws {
        let suite = "StreamShadowsSettings-\(UUID())"
        let defaults = TestStorage.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(StreamViewModel(defaults: defaults, keychain: EmptyKeys(), serverKeychain: EmptyKeys(), browserKeychain: TestWidgetStore()))
    }

    @MainActor
    func testReturnInQuickActionsOpensRequestedSettingsTab() throws {
        try withStudio { model in
            var opened = 0
            model.openSettingsHandler = { opened += 1 }
            let commands = model.quickActions
            XCTAssertEqual(commands.prefix(7).first { $0.id == .tool(.workspace) }?.shortcut, "⌘,")
            let cases: [(String, SettingsTab)] = [
                ("Settings", .general), ("General settings", .general), ("⌘,", .general),
                ("Workspace", .general), ("preferences", .general),
                ("broadcast", .broadcast), ("review before live", .broadcast),
                ("confirm", .broadcast), ("reconnect", .broadcast),
                ("settings shortcuts", .shortcuts), ("updates", .updates)
            ]
            for (index, pair) in cases.enumerated() {
                let (query, expected) = pair
                model.showsCommands = true
                let first = try XCTUnwrap(QuickAction.matches(query, in: commands).first, query)
                model.runQuickAction(first.id)
                XCTAssertEqual(opened, index + 1, query)
                XCTAssertEqual(model.settingsTab, expected, query)
                XCTAssertNil(model.studioTool, query)
                XCTAssertFalse(model.showsCommands, query)
                XCTAssertFalse(model.isEncodingActive, query)
            }
            XCTAssertEqual(QuickAction.matches("Recording Settings", in: commands).first?.id, .output(.recording))
            XCTAssertEqual(QuickAction.matches("Go Live", in: commands).first?.id, .tool(.preflight))
        }
    }

    @MainActor
    func testSettingsExplainCurrentStartAndStopBehavior() throws {
        try withStudio { model in
            let broadcast = BroadcastSettingsPane(model: model)
            let shortcuts = ShortcutsSettingsPane(model: model)
            for review in [false, true] {
                for confirm in [false, true] {
                    model.reviewBeforeLive = review
                    model.confirmBeforeStopping = confirm
                    XCTAssertEqual(broadcast.startDescription.contains("Preflight"), review)
                    XCTAssertEqual(broadcast.startDescription.contains("immediately"), !review)
                    XCTAssertEqual(broadcast.stopDescription.contains("asks for confirmation"), confirm)
                    XCTAssertEqual(broadcast.stopDescription.contains("\(Int(StreamViewModel.stopConfirmationThreshold)) seconds"), confirm)
                    XCTAssertEqual(shortcuts.globalStreamDescription.contains("Preflight"), review)
                    XCTAssertTrue(shortcuts.globalStreamDescription.contains("⌘⌥⇧L"))
                    XCTAssertTrue(shortcuts.globalStreamDescription.contains("immediately without confirmation"))
                }
            }
        }
    }
}
