import AtlasCore
import SwiftUI

@main
struct SpaceAtlasApp: App {
    @State private var model = AtlasModel(
        trendStore: FolderTrendStore(directory: URL.cachesDirectory.appending(path: "io.github.coolcoder54323.spaceatlas")),
        tour: CommandLine.arguments.contains("--scan") ? FirstScanTour() :
            FirstScanTour(defaults: .standard, replay: CommandLine.arguments.contains("--onboarding"))
    )

    private var guiding: Bool {
        model.tour.guidingMap || model.tour.step == .report || (model.onOverview && model.tour.step != .inactive)
    }

    var body: some Scene {
        Window("Space Atlas", id: "atlas") {
            AtlasView(model: model)
                .frame(minWidth: 990, minHeight: 650)
                .preferredColorScheme(.dark)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    AtlasFeedback.shared.silence()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.tour.interrupt()
                }
                .task {
                    model.feedback = AtlasFeedback.shared.play
                    AtlasFeedback.shared.preload()
                    AtlasBackdrop.preload()
                    FileGlyph.prewarmCommonIcons()
                    let arguments = CommandLine.arguments
                    if let position = arguments.firstIndex(of: "--scan"), arguments.indices.contains(position + 1),
                       model.target == nil {
                        model.scan(url: URL(fileURLWithPath: arguments[position + 1], isDirectory: true))
                    }
                    await model.loadLocations()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1260, height: 790)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Scan…", action: model.chooseFolder)
                    .keyboardShortcut("o")
                    .disabled(model.showCollection || guiding)
                Button("Rescan", action: model.rescan)
                    .keyboardShortcut("r")
                    .disabled(guiding || model.showTrends || model.target == nil || model.scanning || model.showCollection)
                Button("Full Refresh", action: model.fullRescan)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(guiding || model.currentURL == nil || model.scanning || model.showCollection || model.showPermissions || model.showTrends)
            }
            CommandGroup(before: .help) {
                Button("Replay Space Atlas Tour", action: model.replayTour)
                    .disabled(model.tour.reviewing || model.scanning || model.showPicker || model.showCollection || model.preview != nil)
                Divider()
            }
            CommandMenu("Navigate") {
                Button(model.showingOtherItems ? "Back to Treemap" : "Parent Folder", action: model.goUp)
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(guiding || model.showCollection || !model.showingMap || model.backDestination == nil)
                Button("Open Selected Item") {
                    if let index = model.selection { model.open(index) }
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(guiding || model.showCollection || !model.showingMap || model.selection == nil)
                Button("Add Selected Item to Collection") {
                    if let index = model.selection { model.stage(index) }
                }
                .keyboardShortcut("d")
                .disabled(guiding || model.showCollection || !model.showingMap || model.selection.flatMap(model.candidate).map(model.isCollected) ?? true)
            }
        }
        Settings {
            FeedbackSettings(feedback: AtlasFeedback.shared)
        }
    }
}
