import SwiftUI

/// The painted spiral is centered at (1084, 450) in the original 1536 × 1024 sky.
/// Anchor that point to the dial, then cover all four edges without stretching.
struct WelcomeLayout {
    let center: CGPoint
    let diameter: CGFloat
    let sky: CGRect

    init(size: CGSize) {
        center = CGPoint(x: size.width * 0.70, y: size.height * 0.43)
        diameter = min(420, size.width * 0.346, size.height * 0.49)
        let spiral = CGPoint(x: 1084, y: 450)
        let artwork = CGSize(width: 1536, height: 1024)
        let scale = max(center.x / spiral.x, (size.width - center.x) / (artwork.width - spiral.x),
                        center.y / spiral.y, (size.height - center.y) / (artwork.height - spiral.y))
        sky = CGRect(x: center.x - scale * spiral.x, y: center.y - scale * spiral.y,
                     width: artwork.width * scale, height: artwork.height * scale)
    }
}

struct AtlasWelcome: View {
    let model: AtlasModel
    let openMap: (DialReading) -> Void
    var sidebarVisible: Bool = false
    var departing: DialReading?
    var home: Location = .home
    var openSettings: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented = false
    @State private var menuVisible = false
    @State private var reveal: CGFloat = 0
    @State private var accessRequest: Location?
    @State private var burst = 0

    private var launching: Bool { departing == nil && model.tour.step == .launch }
    private var paused: Bool { departing?.paused ?? (model.tour.step == .paused) }
    private var guiding: Bool {
        model.tour.step == .ready || model.tour.holdsOverview || departing?.paused == true
    }

    private var drive: Location? {
        if model.tour.holdsOverview, let target = model.target, target.usage != nil { return target }
        let drives = model.volumes.filter { $0.usage != nil }
        return drives.first { $0.url.path == "/System/Volumes/Data" || $0.url.path == "/" } ?? drives.first
    }

    private var reading: DialReading { departing ?? DialReading(model: model, drive: drive) }

    var body: some View {
        GeometryReader { proxy in
            let layout = WelcomeLayout(size: proxy.size)
            let margin = min(104, proxy.size.width * 0.075)
            ZStack(alignment: .topLeading) {
                sky(layout)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 20)
                    introduction(size: min(90, proxy.size.width * 0.082, proxy.size.height * 0.108))
                        .offset(y: menuVisible ? 0 : 20)
                        .opacity(menuVisible && !paused ? 1 : 0)
                    Spacer(minLength: 24)
                    Group {
                        if guiding {
                            quickLinks
                                .disabled(true)
                                .blur(radius: 7)
                                .drawingGroup()
                                .opacity(0.5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        } else {
                            quickLinks
                        }
                    }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: guiding)
                    .offset(y: menuVisible ? 0 : 36)
                    .opacity(menuVisible ? 1 : 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.top, 68)
                .padding(.bottom, min(66, proxy.size.height * 0.073))
                .disabled(paused)
                .accessibilityHidden(paused)

                brand(in: proxy.size)
                    .disabled(paused)
                    .accessibilityHidden(paused)
                if paused {
                    DialPausePrompt(layout: layout, margin: margin, departing: departing != nil)
                        .transition(.opacity)
                }
                if let drive, let usage = drive.usage {
                    VolumeDial(reading: reading, drive: drive, usage: usage, reveal: reveal, burst: burst) {
                        if reading.inspecting {
                            openMap(reading)
                        } else if guiding && !model.permissions.hasFullDiskAccess {
                            accessRequest = drive
                        } else {
                            startScan(drive)
                        }
                    }
                    .frame(width: layout.diameter, height: layout.diameter)
                    .position(layout.center)
                } else if paused {
                    Button("Click to see") { openMap(reading) }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .position(layout.center)
                } else if guiding && !model.scanning {
                    Button("Scan Home") {
                        if model.permissions.hasFullDiskAccess { startScan(home) }
                        else { accessRequest = home }
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .position(layout.center)
                }
                if departing == nil && (model.tour.holdsOverview || model.tour.step == .ready) && menuVisible {
                    Button("Skip tour", action: model.tour.finish)
                        .buttonStyle(AtlasButtonStyle())
                        .padding(.top, 40).padding(.trailing, 34)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("skipTour")
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.36), value: paused)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .disabled(launching || accessRequest != nil)
        .accessibilityHidden(launching || accessRequest != nil)
        .overlay {
            if let location = accessRequest {
                ScanAccessPrompt(model: model, openSettings: openSettings, cancel: { accessRequest = nil }) {
                    accessRequest = nil
                    startScan(location)
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.97).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: accessRequest != nil)
        .overlay {
            if launching {
                LaunchSequence(feedback: { model.feedback($0) }, finish: model.tour.launched)
            }
        }
        .onAppear {
            if departing != nil || model.hasPresentedIntro || reduceMotion {
                presented = true
                menuVisible = true
                reveal = 1
            }
        }
        .task(id: launching) {
            if !launching && departing == nil && !model.hasPresentedIntro && !reduceMotion { await intro() }
        }
        .task { if departing == nil && !reduceMotion { await DialTransition.prepare() } }
        .task { if model.showingWelcome { await model.loadLocations() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.loadLocations() }
        }
    }

    private func startScan(_ location: Location) {
        burst += 1
        model.start(location, fromOverview: true)
    }

    private func sky(_ layout: WelcomeLayout) -> some View {
        AtlasColor.canvas
            .overlay(alignment: .topLeading) {
                if let image = AtlasBackdrop.sky {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.high)
                        .frame(width: layout.sky.width, height: layout.sky.height)
                        .offset(x: layout.sky.minX, y: layout.sky.minY)
                        .opacity(presented ? 1 : 0.64)
                }
            }
            .overlay {
                RadialGradient(colors: [AtlasColor.canvas.opacity(0.76), .clear],
                               center: UnitPoint(x: 0.1, y: 0.07), startRadius: 20, endRadius: 165)
                LinearGradient(colors: [AtlasColor.canvas.opacity(0.53), AtlasColor.canvas.opacity(0.19), .clear],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, AtlasColor.canvas.opacity(0.65)],
                               startPoint: UnitPoint(x: 0.5, y: 0.72), endPoint: .bottom)
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func brand(in size: CGSize) -> some View {
        HStack(spacing: 14) {
            Button {
                model.overviewSidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(AtlasRowStyle())
            .accessibilityLabel(sidebarVisible ? "Hide sidebar" : "Show sidebar")
            .accessibilityIdentifier("toggleSidebar")
            .help(sidebarVisible ? "Hide sidebar" : "Show sidebar")
            .opacity(menuVisible && !guiding ? 1 : 0)
            .disabled(guiding)
            .accessibilityHidden(guiding)
            if !sidebarVisible {
                HStack(spacing: 8) {
                    AtlasLogo().frame(width: 27, height: 27).foregroundStyle(AtlasColor.gold)
                        .rotationEffect(.degrees(presented ? 0 : -100))
                    Text("Space Atlas")
                        .font(.system(size: 23, design: .serif))
                        .tracking(-0.65)
                }
                .shadow(color: .black.opacity(0.7), radius: 4)
            }
        }
        .fixedSize()
        .scaleEffect(presented ? 1 : 1.96)
        .position(x: presented ? (sidebarVisible ? 38 : 122) : size.width / 2 - 46,
                  y: presented ? 54 : size.height / 2)
    }

    private func intro() async {
        model.hasPresentedIntro = true
        do {
            try await Task.sleep(for: .milliseconds(320))
            withAnimation(.smooth(duration: 0.82)) { presented = true }
            try await Task.sleep(for: .milliseconds(200))
            withAnimation(.smooth(duration: 0.68)) { menuVisible = true }
            try await Task.sleep(for: .milliseconds(380))
            if drive != nil && !model.scanning { model.feedback(.reveal) }
            withAnimation(.timingCurve(0.42, 0.05, 0.16, 1, duration: 1.82)) { reveal = 1 }
            try await Task.sleep(for: .milliseconds(1530))
            burst += 1
        } catch { return }
    }

    private var quickLinks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick links").font(.system(size: 16, weight: .semibold))
                .shadow(color: .black.opacity(0.8), radius: 3)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 14) {
                QuickLink(title: "Manage access", icon: "lock.shield") {
                    model.openPanel(.permissions)
                }
                QuickLink(title: "View trends", icon: "chart.line.uptrend.xyaxis") {
                    model.openPanel(.trends)
                }
                QuickLink(title: "Scan Home", icon: home.icon) {
                    model.start(home)
                }
            }
        }
    }

    private var overviewHint: String {
        guard drive != nil else { return "Scan your Home folder to find large files." }
        if reading.inspecting {
            if reading.measuring { return "We’ll pause the scan at about 15% so you can explore the map." }
            if reading.blocked { return "Click the dial to review access to your drive." }
            return reading.live ? "Click the dial to follow your scan on the live map."
                                  : "Click the dial to open your storage map and explore large files."
        }
        return "Click the dial to see what’s taking up space on your Mac."
    }

    private func introduction(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("STORAGE OVERVIEW").tracking(2.2)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AtlasColor.gold)
            VStack(alignment: .leading, spacing: -size * 0.14) {
                Text("Map your")
                Text("storage.").italic().foregroundStyle(AtlasColor.sunlight)
            }
            .font(.system(size: size, design: .serif))
            .tracking(-size * 0.045)
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Text(overviewHint)
                .font(.system(size: 16))
                .lineSpacing(4)
                .foregroundStyle(AtlasColor.ivory.opacity(0.84))
                .frame(maxWidth: 316, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if departing?.live ?? model.scanning {
                    Button("Cancel Scan", action: model.cancel)
                        .buttonStyle(AtlasButtonStyle())
                        .keyboardShortcut(.cancelAction)
                } else if model.target != nil, model.result != nil || model.awaitingFirstScan,
                          !reading.inspecting, !guiding {
                    Button("Back to scan", action: model.inspectWelcomeScan)
                        .buttonStyle(AtlasButtonStyle())
                }
            }
        }
        .shadow(color: .black.opacity(0.42), radius: 5, y: 2)
    }
}

private struct QuickLink: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if enabled {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
                .accessibilityLabel(title)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(AtlasColor.gold)
                .frame(width: 26)
            Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .foregroundStyle(hovered ? AtlasColor.gold : AtlasColor.secondary)
                .offset(x: hovered ? 2 : 0, y: hovered ? -2 : 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 62)
        .background(
            LinearGradient(colors: [AtlasColor.panel.opacity(0.89), AtlasColor.rail.opacity(0.95)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(hovered ? AtlasColor.gold : .white.opacity(0.21))
        }
        .contentShape(Rectangle())
    }
}
