import SwiftUI

struct TourPracticeView: View {
    let model: AtlasModel
    private var tour: FirstScanTour { model.tour }

    var body: some View {
        if let practice = tour.practice {
            let map = practice.map
            MapView(model: map, result: practice.folder.scan, indices: map.orderedItems,
                    selection: map.selection, scope: practice.folder.scan.rootURL)
                .onAppear {
                    map.feedback = { [weak model] in model?.feedback($0) }
                    model.feedback(.practice)
                }
        } else if tour.step == .trashed {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 43, weight: .light))
                    .foregroundStyle(AtlasColor.gold)
                    .accessibilityHidden(true)
                Text("Both practice files moved to Trash.")
                    .font(.system(size: 31, design: .serif)).tracking(-0.7)
                Button(action: tour.finish) {
                    Label("Back to my map", systemImage: "arrow.left").padding(4)
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                if !tour.trashedURLs.isEmpty {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(tour.trashedURLs)
                    }
                    .buttonStyle(AtlasRowStyle())
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                }
            }
        } else if let error = tour.practiceError {
            VStack(spacing: 16) {
                Text(error)
                Button("Try again", action: tour.openPractice)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
            }
        } else {
            ProgressView("Opening practice folder…")
        }
    }
}
