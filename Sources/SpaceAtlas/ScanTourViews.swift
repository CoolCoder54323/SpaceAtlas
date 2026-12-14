import SwiftUI

/// Between the welcome artwork and the real dial, so the entire dial remains clickable.
struct DialPausePrompt: View {
    let layout: WelcomeLayout
    let margin: CGFloat
    let departing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let side = layout.diameter
            let size = min(70, proxy.size.height * 0.081, proxy.size.width * 0.056)
            let width = layout.center.x - side * 0.54 - margin
            ZStack(alignment: .topLeading) {
                AtlasColor.canvas.opacity(0.84)
                Circle()
                    .stroke(AtlasColor.gold.opacity(0.56), lineWidth: 1)
                    .frame(width: side, height: side)
                    .shadow(color: AtlasColor.gold, radius: 6)
                    .position(layout.center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 17) {
                    Label {
                        Text("SCAN PAUSED").tracking(2)
                    } icon: {
                        Image(systemName: "pause.circle")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AtlasColor.gold)
                    VStack(alignment: .leading, spacing: -size * 0.12) {
                        Text("Step inside")
                        Text("the map.").italic().foregroundStyle(AtlasColor.sunlight)
                    }
                    .font(.system(size: size, design: .serif))
                    .tracking(-size * 0.04)
                    Text("Press **Click to see** on the dial. Your scan stays paused while you explore the first tile.")
                        .font(.system(size: 16))
                        .lineSpacing(4)
                        .frame(maxWidth: 310, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: width, alignment: .leading)
                .position(x: margin + width / 2, y: layout.center.y)
                .accessibilityElement(children: .combine)
                .accessibilityFocused($focused)
                let tip = CGPoint(x: layout.center.x - side * 0.41, y: layout.center.y + side * 0.31)
                Path { p in
                    p.move(to: CGPoint(x: tip.x - side * 0.64, y: tip.y + side * 0.19))
                    p.addQuadCurve(to: tip, control: CGPoint(x: tip.x - side * 0.28, y: tip.y + side * 0.32))
                    p.addLine(to: CGPoint(x: tip.x - 18, y: tip.y + 3))
                    p.move(to: tip)
                    p.addLine(to: CGPoint(x: tip.x - 3, y: tip.y + 18))
                }
                .trim(from: 0, to: appeared || reduceMotion || departing ? 1 : 0)
                .stroke(AtlasColor.sunlight, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).delay(0.2), value: appeared)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            appeared = true
            focused = !departing
        }
    }
}

struct TourFolderTarget {
    let name: String
    let rect: CGRect
    let click: @MainActor () -> Void
}

/// The spotlight and its hit area follow the same rectangle as the live tile.
struct TourFolderSpotlight: View {
    let target: TourFolderTarget
    let pinned: Bool

    var body: some View {
        let rect = target.rect
        ZStack(alignment: .topLeading) {
            TourCutout(rect: rect)
                .fill(AtlasColor.canvas.opacity(0.57), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            Button(action: target.click) {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(AtlasColor.sunlight, lineWidth: 2)
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 7) {
                            TourPointer()
                            if rect.width >= 162 {
                                Text(pinned ? "Click to open" : "Click to pin")
                                    .font(.system(size: 12, weight: .semibold))
                                    .frame(width: 80, alignment: .leading)
                            }
                        }
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(AtlasColor.canvas, in: Capsule())
                        .overlay { Capsule().strokeBorder(AtlasColor.gold.opacity(0.7)) }
                        .foregroundStyle(AtlasColor.gold)
                        .shadow(color: .black.opacity(0.55), radius: 6)
                        .padding(10)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinned ? "Open \(target.name)" : "Pin a preview of \(target.name)")
            .accessibilityIdentifier("tourFolder")
            .keyboardShortcut(.defaultAction)
            .position(x: rect.midX, y: rect.midY)
        }
    }
}

private struct TourCutout: Shape {
    let rect: CGRect

    func path(in bounds: CGRect) -> Path {
        var path = Path(bounds)
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: 9, height: 9))
        return path
    }
}

struct TourPointer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        Image(systemName: "cursorarrow.click")
            .font(.system(size: 15, weight: .semibold))
            .overlay {
                if !reduceMotion {
                    Circle().stroke(lineWidth: 1.4)
                        .frame(width: 16, height: 16)
                        .scaleEffect(pulsing ? 1.85 : 0.5)
                        .opacity(pulsing ? 0 : 0.8)
                        .animation(.easeOut(duration: 1.35).repeatForever(autoreverses: false), value: pulsing)
                }
            }
            .onAppear { pulsing = true }
            .accessibilityHidden(true)
    }
}

/// Replace navigation with one instruction at a time. The tray stays where
/// users will find it after the tour.
struct MapTourGuide: View {
    let model: AtlasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.collectionFlight) private var flight
    @AccessibilityFocusState private var focused: Bool
    private var tour: FirstScanTour { model.tour }
    private var arriving: Bool {
        tour.practice?.map.collection.contains { flight?.inFlight[$0.id] != nil } == true
    }
    private var chapter: Int {
        switch tour.step {
        case .opening, .live, .pinned, .inside, .waiting, .report: 1
        case .creating, .practiceFailed: 2
        case .files: tour.readyToReview ? 3 : 2
        default: 3
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AtlasLogo().frame(width: 29, height: 29)
                Text("Space Atlas").font(.system(size: 24, design: .serif)).tracking(-0.65)
            }
            .atlasHeader()
            Spacer(minLength: 18)
            HStack(spacing: 6) {
                ForEach(1...3, id: \.self) { index in
                    Capsule().fill(index <= chapter ? AtlasColor.gold : AtlasColor.stroke)
                        .frame(height: 3)
                }
            }
            .accessibilityHidden(true)
            Text("STEP \(chapter) OF 3").tracking(1.7)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AtlasColor.gold)
                .padding(.top, 18)
            VStack(alignment: .leading, spacing: 12) {
                Text(heading)
                    .font(.system(size: 31, design: .serif)).tracking(-0.9)
                    .accessibilityAddTraits(.isHeader)
                Text(instructions)
                    .font(.system(size: 14)).lineSpacing(4)
                    .foregroundStyle(AtlasColor.ivory.opacity(0.89))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            .id(tour.step)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
            .accessibilityFocused($focused)
            if tour.targetsFolder {
                Button(action: {
                    model.selection = nil
                    tour.showResults()
                }) {
                    Label(tour.folderName == nil ? "See scan results" : "Skip to results", systemImage: "arrow.right")
                        .padding(.vertical, 6)
                }
                .buttonStyle(AtlasRowStyle())
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tour.folderName == nil ? AtlasColor.gold : AtlasColor.secondary)
                .padding(.top, 14)
            }
            Spacer(minLength: 18)
            progress
            if tour.readyToReview && !arriving {
                HStack {
                    TourPointer()
                    Text("Open Collection")
                    Image(systemName: "arrow.down")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(AtlasColor.gold)
                .transition(.opacity)
                .padding(.bottom, 12)
                .accessibilityHidden(true)
            }
            CollectionTray(model: model)
                .opacity(chapter == 1 ? 0.47 : 1)
                .accessibilityHidden(!tour.readyToReview)
                .shadow(color: tour.readyToReview && !arriving ? AtlasColor.gold.opacity(0.24) : .clear, radius: 12)
                .padding(.bottom, 20)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            AtlasBackdrop(scene: .map, emphasis: 0.54)
            LinearGradient(colors: [AtlasColor.canvas.opacity(0.12), AtlasColor.rail.opacity(0.64), AtlasColor.canvas.opacity(0.94)],
                           startPoint: .top, endPoint: .bottom)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: tour.step)
        .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: arriving)
        .onChange(of: tour.step, initial: true) { focused = true }
    }

    private var progress: some View {
        let paused = tour.isScanPaused
        let bytes = tour.summary?.bytes ?? model.progress?.bytes ?? 0
        let files = tour.summary?.files ?? model.progress?.snapshot?.files ?? 0
        let rendered = String(localized: "\(formatBytes(bytes))  ·  \(files.formatted()) files")
        return VStack(alignment: .leading, spacing: 10) {
            Label(paused ? "Scan paused" : tour.summary == nil ? "Scanning" : "Scan complete",
                  systemImage: paused ? "pause.circle" : tour.summary == nil ? "waveform.path.ecg" : "checkmark.circle")
                .foregroundStyle(AtlasColor.gold)
            ScanPulse(complete: tour.summary != nil, estimate: paused ? FirstScanTour.pauseFraction : model.estimatedScanFraction)
            LiveScanNumber(text: rendered, isLive: model.scanning && !paused && tour.summary == nil,
                           size: 12, weight: .medium, color: AtlasColor.secondaryNS, minimumScale: 0.8)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.bottom, 26)
    }

    private var heading: String {
        switch tour.step {
        case .pinned: "Look inside."
        case .inside: "One level deeper."
        case .waiting, .report: "Your scan results."
        case .creating, .practiceFailed: "Try a cleanup."
        case .files where tour.practice?.map.pendingRemoval != nil: "Choose Remove."
        case .files where !tour.readyToReview:
            tour.practice?.map.collection.isEmpty == true ? "Try a cleanup." : "One more file."
        case .files, .review: "Review first."
        case .trashed: "All clear."
        default: "Read the map."
        }
    }

    private var instructions: String {
        switch tour.step {
        case .pinned:
            return "You pinned a preview. Click the same tile again to open the folder and resume scanning."
        case .inside:
            return "The map now shows what’s inside this folder. Click Back above the map to return."
        case .waiting, .report:
            return "Your results will appear as soon as the scan finishes."
        case .creating, .practiceFailed:
            return "Practice with two temporary files. Your own files and Collection stay separate."
        case .files where tour.practice?.map.pendingRemoval != nil:
            return "Click Remove to add this file to Collection. It stays on disk until you confirm."
        case .files where !tour.readyToReview:
            if let first = tour.practice?.map.collection.first {
                return "You added \(first.name). Hover over the other tile, click its trash can, then choose Remove."
            }
            return "This folder contains two temporary files. Hover over either tile and click the trash can in its top-left corner."
        case .files, .review:
            return arriving ? "Watch the tiles fly into Collection." : "Open Collection below. Check both practice files, then choose Move to Trash."
        case .trashed:
            return "You can restore both files from Trash. Space becomes available when you empty Trash."
        default:
            let intro = "Larger tiles use more space."
            if let folder = tour.folderName {
                let title = folder.count > 40 || folder.contains(where: \.isNewline) ? "the highlighted tile" : "“\(folder)”"
                return intro + " Your scan is paused so the tiles stay still.\n\nClick \(title) to pin a preview."
            }
            return tour.targetsFolder ? "There’s no folder to preview here. Choose See scan results to resume scanning." : intro
        }
    }
}

struct TourMapHeader: View {
    let model: AtlasModel

    var body: some View {
        HStack(spacing: 16) {
            if model.backDestination != nil {
                Button(action: model.goUp) {
                    HStack { TourPointer(); Label("Back", systemImage: "arrow.backward") }
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("parentFolder")
            }
            if model.tour.practicing {
                Image(systemName: "folder.fill").foregroundStyle(AtlasColor.gold).font(.title2)
            }
            Text(verbatim: model.tour.practicing ? "Practice Folder" : model.currentTitle)
                .font(.system(size: 30, design: .serif)).tracking(-0.8)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            if let practice = model.tour.practice {
                Text("\(practice.map.collection.count) of 2 collected")
                    .foregroundStyle(AtlasColor.secondary).monospacedDigit()
            }
            if model.scanning {
                Button("Cancel scan", action: model.cancel).buttonStyle(AtlasRowStyle())
            }
            Button(model.tour.step == .trashed ? "Done" : "Skip tour", action: model.tour.finish)
                .buttonStyle(AtlasButtonStyle())
                .accessibilityIdentifier("skipTour")
        }
        .padding(.horizontal, 24)
        .atlasHeader()
    }
}
