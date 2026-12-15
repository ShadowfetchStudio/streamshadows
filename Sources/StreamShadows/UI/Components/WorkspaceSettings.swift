import SwiftUI

struct WorkspaceSettings: View {
    @ObservedObject var model: StreamViewModel

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                StudioSection(title: "Layout", icon: "rectangle.3.group") {
                    HStack {
                        Text("Appearance")
                        Spacer()
                        Picker("Appearance", selection: $model.studioAppearance) {
                            ForEach(StudioAppearance.allCases) { item in Text(item.title).tag(item) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    HStack {
                        Toggle("Show inspector", isOn: Binding(get: { !model.inspectorHidden },
                                                               set: { model.inspectorHidden = !$0 }))
                        Spacer()
                        Toggle("Compact audio mixer", isOn: $model.mixerCollapsed)
                        Spacer()
                        Button("Reset Layout") { model.runQuickAction(.resetLayout) }
                    }
                    if model.isFocusPreview {
                        Text("Exit Focus with ⌘⇧F to see your layout changes.")
                            .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    }
                }
                StudioSection(title: "Preview", icon: "viewfinder") {
                    Toggle("Show framing guides", isOn: $model.guidesVisible)
                    HStack {
                        ForEach(PreviewGuide.allCases) { guide in
                            Toggle(guide.title, isOn: Binding(get: { model.visibleGuides.contains(guide) },
                                                              set: { _ in model.toggleGuide(guide) }))
                        }
                    }
                    Text("⌘⇧G toggles your guides. They stay out of your video and snapshots.")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    Divider()
                    Toggle("Performance mode", isOn: $model.performanceMode)
                    Text("Limits preview to 12 fps and 640 pixels on the long edge. Output quality stays the same.")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                }
                StudioSection(title: "Broadcast", icon: "dot.radiowaves.left.and.right") {
                    Toggle("Review preflight before going live", isOn: $model.reviewBeforeLive)
                    Text("When enabled, start buttons and shortcuts open Preflight. Only Go Live in that window starts the stream. Stop and automatic reconnect work as usual.")
                        .font(.callout).foregroundStyle(StudioStyle.secondaryInk)
                    Toggle("Hide StreamShadows when capturing a display", isOn: $model.excludeSelfFromCapture)
                }
            }
        }.scrollBounceBehavior(.basedOnSize)
    }
}
