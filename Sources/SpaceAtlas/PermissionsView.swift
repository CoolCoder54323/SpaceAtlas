import AppKit
import AtlasCore
import SwiftUI

struct PermissionsView: View {
    let model: AtlasModel

    private var approved: [FolderPermissions.Approval] {
        model.permissions.approved.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    private var skipped: [URL] {
        let saved = Set(approved.map { path($0.url) })
        return model.permissions.requested.filter { !saved.contains(path($0)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func needsRepair(_ approval: FolderPermissions.Approval) -> Bool {
        model.permissions.paused.contains(approval.id) || model.permissions.unavailable.contains(approval.id) ||
            model.permissions.denied.contains { path($0) == path(approval.url) }
    }

    private func path(_ url: URL) -> String { FolderAccess.path(url.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Button { model.showPermissions = false } label: {
                    Label(model.target == nil || model.showingWelcome ? "Back to Overview" : "Back to Scan", systemImage: "chevron.left")
                }
                .buttonStyle(AtlasButtonStyle())
                .keyboardShortcut(.cancelAction)
                Spacer()
                if model.scanning {
                    Label("Scan in progress", systemImage: "waveform")
                        .font(.system(size: 11))
                        .foregroundStyle(AtlasColor.secondary)
                }
            }
            .padding(.horizontal, 22)
            .atlasHeader()
            .background(AtlasColor.rail.opacity(0.62))
            Divider().overlay(AtlasColor.stroke)

            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    HStack(alignment: .center, spacing: 15) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Folder Access")
                                .font(.system(size: 38, weight: .regular, design: .serif))
                                .tracking(-1)
                                .accessibilityAddTraits(.isHeader)
                            Text("Check Full Disk Access and review the folders saved for scanning.")
                                .foregroundStyle(AtlasColor.secondary)
                                .font(.system(size: 13))
                        }
                        Spacer()
                        Button { model.grantFolderAccess() } label: {
                            Label("Add Folder…", systemImage: "plus")
                        }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .disabled(model.selectingFolder)
                        .accessibilityIdentifier("grantFolderAccess")
                    }

                    fullDiskAccessCard
                    folderGroup("Saved folders  ·  \(approved.count)") {
                        if approved.isEmpty {
                            Label("Use Add Folder or Save & Scan to remember a location.", systemImage: "folder.badge.plus")
                                .foregroundStyle(AtlasColor.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(18)
                                .background(AtlasColor.rail)
                        }
                        ForEach(approved) { approval in
                            let repair = needsRepair(approval)
                            folderRow(approval.url, icon: repair ? "folder.badge.questionmark" : "folder.fill") {
                                if repair {
                                    requirementBadge("Unavailable", isFullDisk: true)
                                    if FolderPermissions.requirement(for: approval.url) == .fullDiskAccess {
                                        Button("Settings…", action: openSystemSettings).buttonStyle(AtlasButtonStyle())
                                    } else {
                                        Button("Reconnect…") { model.grantFolderAccess(approval.url) }
                                            .buttonStyle(AtlasButtonStyle())
                                            .disabled(model.selectingFolder)
                                    }
                                } else {
                                    if approval.locationOnly {
                                        requirementBadge("Location only", isFullDisk: false)
                                    }
                                    Button("Scan") { model.scan(url: approval.url) }
                                        .buttonStyle(AtlasButtonStyle())
                                        .accessibilityLabel("Scan \(title(for: approval.url))")
                                }
                                Button("Forget") { model.forgetFolderAccess(approval) }
                                    .buttonStyle(AtlasButtonStyle())
                                    .help("Remove this shortcut without deleting any files")
                                    .accessibilityLabel("Forget \(title(for: approval.url))")
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Forgetting a folder leaves its files and macOS privacy settings unchanged.")
                        if approved.contains(where: { $0.locationOnly }) {
                            Text("For folders marked Location only, macOS may ask for permission when you scan.")
                        }
                        Label("Drive and Home scans skip your Music folder and Apple Music libraries. Select either directly to scan it.", systemImage: "music.note")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    if !skipped.isEmpty {
                        DisclosureGroup {
                            Text("These folders were skipped or blocked during scans. They haven’t been added to your saved folders.")
                                .foregroundStyle(AtlasColor.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                            LazyVStack(spacing: 1) {
                                ForEach(skipped, id: \.self) { url in
                                    folderRow(url, icon: "lock") {
                                        if FolderPermissions.requirement(for: url) == .fullDiskAccess {
                                            requirementBadge("Full Disk Access", isFullDisk: false)
                                            Button("Settings…", action: openSystemSettings)
                                                .buttonStyle(AtlasButtonStyle())
                                        } else {
                                            grantButton(for: url)
                                        }
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        } label: {
                            Text("Skipped during scans  ·  \(skipped.count)").fontWeight(.medium)
                        }
                        .padding(15)
                        .background(AtlasColor.panel.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .frame(maxWidth: 880, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
        .background {
            AtlasBackdrop(scene: .access, emphasis: 0.6)
            LinearGradient(colors: [AtlasColor.panel.opacity(0.6), AtlasColor.canvas.opacity(0.35), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .accessibilityIdentifier("permissionsView")
        .onAppear { model.refreshPermissionStatus() }
    }

    private var fullDiskAccessCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Image(systemName: model.permissions.hasFullDiskAccess ? "checkmark.shield.fill" : "lock.shield")
                    .foregroundStyle(model.permissions.hasFullDiskAccess ? AtlasColor.gold : AtlasColor.secondary)
                Text("Full Disk Access")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                requirementBadge(
                    model.permissions.hasFullDiskAccess ? "Access detected" : "Not detected",
                    isFullDisk: model.permissions.hasFullDiskAccess
                )
            }
            Text("Optional. Use Full Disk Access for protected locations like Mail and Messages. Add Space Atlas in System Settings, then relaunch the app if macOS asks you to.")
                .font(.system(size: 12))
                .foregroundStyle(AtlasColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 9) {
                openSettingsButton
                Button("Check Again") { model.refreshPermissionStatus() }
                    .buttonStyle(AtlasButtonStyle())
                if model.target != nil {
                    Button("Retry Scan") {
                        model.refreshPermissionStatus()
                        model.showPermissions = false
                        model.rescan()
                    }
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(model.scanning)
                }
            }
        }
        .padding(17)
        .background(AtlasColor.rail.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AtlasColor.stroke))
    }

    private var openSettingsButton: some View {
        Button("Open System Settings…", action: openSystemSettings)
            .buttonStyle(AtlasButtonStyle())
    }

    private func requirementBadge(_ title: String, isFullDisk: Bool) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(isFullDisk ? AtlasColor.gold : AtlasColor.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background((isFullDisk ? AtlasColor.gold : AtlasColor.secondary).opacity(0.12), in: Capsule())
    }

    private func folderGroup<Rows: View>(
        _ title: String,
        headerAction: AnyView? = nil,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                headerAction
            }
            VStack(spacing: 1, content: rows)
                .padding(1)
                .background(AtlasColor.stroke, in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func folderRow<Actions: View>(_ url: URL, icon: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(AtlasColor.gold).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title(for: url)).font(.system(size: 13, weight: .medium))
                Text(url.path).font(.system(size: 11)).foregroundStyle(AtlasColor.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .help(url.path)
            Spacer(minLength: 8)
            actions()
        }
        .padding(11)
        .background(AtlasColor.canvas)
    }

    private func title(for url: URL) -> String { url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent }

    private func grantButton(for url: URL) -> some View {
        Button("Add Folder…") { model.grantFolderAccess(url) }
            .buttonStyle(AtlasButtonStyle())
            .disabled(model.selectingFolder)
            .accessibilityLabel("Save access to \(title(for: url))")
    }
}

struct BlockedScanView: View {
    let model: AtlasModel
    let url: URL

    var body: some View {
        let needsFullDiskAccess = FolderPermissions.requirement(for: url) == .fullDiskAccess
        VStack(spacing: 12) {
            Image(systemName: "lock.circle").font(.system(size: 30)).foregroundStyle(AtlasColor.gold)
                .accessibilityHidden(true)
            Text("Can’t scan \(model.label(url))")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(needsFullDiskAccess
                 ? "macOS blocked this folder. To scan it, add Space Atlas under Full Disk Access, then retry."
                 : "macOS blocked this folder. Choose it to grant access, or retry if you’ve already changed its permissions.")
                .foregroundStyle(AtlasColor.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 410)
            HStack(spacing: 8) {
                if needsFullDiskAccess {
                    Button("Open System Settings…", action: openSystemSettings)
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                } else {
                    Button("Choose Folder…") { model.grantFolderAccess(url) }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .disabled(model.selectingFolder)
                }
                Button("Retry Scan") {
                    model.refreshPermissionStatus()
                    model.rescan()
                }
                .buttonStyle(AtlasButtonStyle())
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("blockedScanView")
    }
}

let fullDiskAccessSettingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!

@MainActor
private func openSystemSettings() {
    NSWorkspace.shared.open(fullDiskAccessSettingsURL)
}
