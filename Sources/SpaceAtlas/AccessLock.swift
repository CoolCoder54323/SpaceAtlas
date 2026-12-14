import SwiftUI

enum AccessPhase {
    case locked, primed, released, confirmed

    var isGreen: Bool { self == .released || self == .confirmed }
}

struct AccessLock: View {
    let phase: AccessPhase

    var body: some View {
        ZStack {
            if phase == .confirmed {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .transition(.scale(scale: 0.55).combined(with: .opacity))
            } else {
                lock
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .frame(width: 18, height: 16)
        .accessibilityHidden(true)
    }

    private var lock: some View {
        let open = phase == .released
        let primed = phase == .primed
        return ZStack {
            // Keep the left leg seated while the free end clears the lock body.
            Path { path in
                path.move(to: CGPoint(x: 5.5, y: 9))
                path.addLine(to: CGPoint(x: 5.5, y: 5))
                path.addArc(center: CGPoint(x: 9, y: 5), radius: 3.5,
                            startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                path.addLine(to: CGPoint(x: 12.5, y: 8))
            }
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(open ? -54 : 0), anchor: UnitPoint(x: 5.5 / 18, y: 0.5))
            .offset(y: primed ? 1.5 : 0)

            RoundedRectangle(cornerRadius: 2.2)
                .frame(width: 13, height: 9)
                .overlay {
                    Capsule().fill(open ? DialPalette.lightGreen.accent : AtlasColor.gold)
                        .frame(width: 2, height: 3.5)
                }
                .offset(y: 3.5)

            ForEach(-1...1, id: \.self) { index in
                Capsule()
                    .frame(width: 1.5, height: 3.5)
                    .offset(y: open ? -7 : -2)
                    .rotationEffect(.degrees(44 + Double(index) * 42))
                    .offset(x: 3, y: -3)
                    .opacity(open ? 1 : 0)
            }
        }
        .frame(width: 18, height: 16)
        .scaleEffect(primed ? 0.92 : open ? 1.16 : 1)
        .offset(y: open ? -1 : 0)
        .animation(open ? .spring(duration: 0.31, bounce: 0.36) : .easeIn(duration: 0.13), value: phase)
    }
}

/// Optional, shown only when the user asks to begin their guided scan.
struct ScanAccessPrompt: View {
    let model: AtlasModel
    let openSettings: @MainActor (URL) -> Bool
    let cancel: () -> Void
    let scan: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = AccessPhase.locked
    @State private var checking = false
    @State private var failed = false
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        ZStack {
            AtlasColor.canvas.opacity(0.72)
                .contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("OPTIONAL", systemImage: "lock.shield")
                        .font(.system(size: 11, weight: .semibold)).tracking(1.6)
                        .foregroundStyle(AtlasColor.gold)
                    Spacer()
                    Button(action: cancel) {
                        Image(systemName: "xmark").frame(width: 26, height: 26)
                    }
                    .buttonStyle(AtlasRowStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel scan")
                }
                Text(phase.isGreen ? "Full Disk Access is on." : "Include protected folders?")
                    .font(.system(size: 31, design: .serif)).tracking(-0.8)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focused)
                Text(message)
                    .font(.system(size: 14)).lineSpacing(4)
                    .foregroundStyle(AtlasColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    if !phase.isGreen {
                        Button("Scan without access", action: scan)
                            .buttonStyle(AtlasButtonStyle())
                            .accessibilityIdentifier("scanWithoutAccess")
                    }
                    Spacer(minLength: 0)
                    Button {
                        if phase.isGreen {
                            scan()
                        } else {
                            checking = openSettings(fullDiskAccessSettingsURL)
                            failed = !checking
                        }
                    } label: {
                        HStack(spacing: 8) {
                            AccessLock(phase: phase)
                            Text(phase.isGreen ? "Start scan" : "Allow Full Disk Access")
                        }
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true, confirmed: phase.isGreen))
                    .accessibilityIdentifier("checkPermissions")
                }
                .padding(.top, 8)
            }
            .padding(28)
            .frame(width: 474)
            .background {
                AtlasColor.canvas
                AtlasBackdrop(scene: .access, emphasis: 0.52)
                AtlasColor.canvas.opacity(0.52)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(AtlasColor.gold.opacity(0.4)) }
            .shadow(color: .black.opacity(0.4), radius: 30, y: 12)
        }
        .foregroundStyle(AtlasColor.ivory)
        .accessibilityAddTraits(.isModal)
        .onAppear { focused = true }
        .task(id: checking) {
            guard checking else { return }
            for _ in 0..<120 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                model.refreshPermissionStatus()
                if model.permissions.hasFullDiskAccess { break }
            }
            checking = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissionStatus()
        }
        .task(id: model.permissions.hasFullDiskAccess) {
            guard model.permissions.hasFullDiskAccess else { phase = .locked; return }
            guard !reduceMotion else { phase = .confirmed; return }
            withAnimation(.easeIn(duration: 0.13)) { phase = .primed }
            do {
                try await Task.sleep(for: .milliseconds(130))
                model.feedback(.unlock)
                withAnimation(.spring(duration: 0.45, bounce: 0.13)) { phase = .released }
                try await Task.sleep(for: .milliseconds(310))
                withAnimation(.spring(duration: 0.32, bounce: 0.25)) { phase = .confirmed }
            } catch { return }
        }
    }

    private var message: String {
        if phase.isGreen { return "Space Atlas can now include protected folders like Mail and Messages in this scan." }
        if failed { return "Open System Settings → Privacy & Security → Full Disk Access and enable Space Atlas. You can also scan without it." }
        if checking { return "Enable Space Atlas in System Settings, then return here. If macOS asks you to reopen the app, start the scan again." }
        return "Full Disk Access lets Space Atlas measure Mail, Messages and other protected folders. You can skip them and change this later in Folder Access."
    }
}
