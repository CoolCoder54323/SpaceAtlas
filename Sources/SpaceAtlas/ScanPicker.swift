import AppKit
import SwiftUI

struct ScanPicker: View {
    private enum Section: String, CaseIterable {
        case volumes = "Volumes"
        case places = "Places"
        case apps = "Applications"
    }

    let model: AtlasModel
    let browse: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabs
    @State private var section: Section = .volumes
    @State private var selectedID: URL?
    @State private var apps: [Location] = []
    @State private var loadedApps = false
    @State private var loadedLocations = false
    @State private var query = ""

    private var places: [Location] {
        let existing = Set(model.places.map { $0.url.standardizedFileURL.path })
        return model.places + model.permissions.approved.compactMap { saved in
            guard !existing.contains(saved.url.path), !model.permissions.paused.contains(saved.id),
                  !model.permissions.unavailable.contains(saved.id) else { return nil }
            return Location(title: saved.url.lastPathComponent.isEmpty ? "/" : saved.url.lastPathComponent,
                            url: saved.url, icon: "folder.fill", usage: nil)
        }
    }

    private var choices: [Location] {
        let locations = switch section {
        case .places: places
        case .apps: apps
        case .volumes: model.volumes
        }
        guard !query.isEmpty else { return locations }
        return locations.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        let locations = choices
        let selection = locations.first { $0.id == selectedID }

        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                Text("Choose what to scan")
                    .font(.system(size: 33, weight: .regular, design: .serif))
                    .tracking(-1)
                    .accessibilityAddTraits(.isHeader)

                tabBar
                searchField
                results(locations)

                HStack {
                    Button("Browse…", action: browse)
                        .buttonStyle(AtlasButtonStyle())
                        .accessibilityIdentifier("browseFolders")
                    Spacer()
                    Button {
                        model.showPicker = false
                    } label: {
                        Text("Cancel")
                            .font(.system(size: 13))
                            .padding(.leading, 8)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("cancelPicker")
                }
            }
            .padding(25)
            .frame(width: 446)
            .background {
                LinearGradient(colors: [AtlasColor.panel.opacity(0.9), AtlasColor.canvas],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }

            Rectangle().fill(AtlasColor.stroke).frame(width: 1)
            preview(selection)
        }
        .frame(width: 765, height: 495)
        .foregroundStyle(AtlasColor.ivory)
        .background(AtlasColor.canvas)
        .task {
            async let refreshLocations: Void = model.loadLocations()
            apps = await Task.detached(priority: .userInitiated) { installedApps() }.value
            loadedApps = true
            await refreshLocations
            loadedLocations = true
        }
    }

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(Section.allCases, id: \.self) { option in
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.18)) {
                        section = option
                    }
                    selectedID = nil
                    query = ""
                } label: {
                    Text(option.rawValue)
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .background {
                            if section == option {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(.white.opacity(0.13))
                                    .matchedGeometryEffect(id: "selected-tab", in: tabs)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(section == option ? AtlasColor.ivory : AtlasColor.secondary)
                .accessibilityAddTraits(section == option ? .isSelected : [])
                .accessibilityIdentifier("pickerTab-\(option.rawValue)")
            }
        }
        .padding(3)
        .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(AtlasColor.secondary)
            TextField("Filter \(section.rawValue.lowercased())", text: $query)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("pickerFilter")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(AtlasColor.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .font(.system(size: 12))
        .padding(9)
        .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(AtlasColor.stroke) }
    }

    private func results(_ locations: [Location]) -> some View {
        ScrollView {
            if locations.isEmpty {
                Text(emptyStateText)
                    .font(.system(size: 12))
                    .foregroundStyle(AtlasColor.secondary)
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            LazyVStack(spacing: 2) {
                ForEach(locations) { location in
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selectedID = location.id }
                    } label: {
                        HStack(spacing: 10) {
                            glyph(location, size: 26)
                            Text(location.title)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            if section == .places && model.permissions.approved.contains(where: { $0.url.path == location.url.path }) {
                                Text("Saved").font(.caption).foregroundStyle(AtlasColor.gold)
                            }
                            if let usage = location.usage {
                                Text("\(formatBytes(usage.free)) free")
                                    .font(.system(size: 11))
                                    .foregroundStyle(AtlasColor.secondary)
                            }
                            if selectedID == location.id {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(AtlasColor.gold)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(AtlasRowStyle(selected: selectedID == location.id))
                    .simultaneousGesture(TapGesture(count: 2).onEnded { start(location) })
                    .accessibilityAddTraits(selectedID == location.id ? .isSelected : [])
                    .help(location.url.path)
                }
            }
        }
        .id(section)
        .frame(maxHeight: .infinity)
    }

    private func preview(_ location: Location?) -> some View {
        ZStack {
            AtlasBackdrop(scene: .picker, emphasis: 0.85)
            LinearGradient(colors: [.clear, .black.opacity(0.57)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 11) {
                Spacer()
                if let location {
                    glyph(location, size: 88)
                        .shadow(color: .black.opacity(0.33), radius: 12, y: 5)
                    Text(location.title)
                        .font(.system(size: 30, weight: .regular, design: .serif))
                        .tracking(-0.7)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                    Text(location.url.deletingLastPathComponent().path(percentEncoded: false))
                        .font(.system(size: 11))
                        .foregroundStyle(AtlasColor.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                } else {
                    AtlasMark()
                        .foregroundStyle(AtlasColor.gold)
                        .frame(width: 71, height: 71)
                    Text("Select a location")
                        .font(.system(size: 28, weight: .regular, design: .serif))
                }
                Spacer()
                Button {
                    if let location { start(location) }
                } label: {
                    Label("Scan", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(location == nil)
                .accessibilityIdentifier("confirmScan")
            }
            .padding(27)
        }
    }

    @ViewBuilder
    private func glyph(_ location: Location, size: CGFloat) -> some View {
        if location.icon == "app" {
            FileGlyph(source: .application(location.url), size: size)
        } else {
            Image(systemName: location.icon)
                .font(.system(size: size * 0.53, weight: .medium))
                .foregroundStyle(AtlasColor.gold)
                .frame(width: size, height: size)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: size * 0.24))
                .overlay { RoundedRectangle(cornerRadius: size * 0.24).strokeBorder(AtlasColor.stroke) }
                .accessibilityHidden(true)
        }
    }

    private var emptyStateText: String {
        if section == .apps && !loadedApps { return "Finding installed applications…" }
        if section == .volumes && !loadedLocations && model.volumes.isEmpty { return "Finding mounted volumes…" }
        return "No matching locations"
    }

    private func start(_ location: Location) {
        model.showPicker = false
        model.start(location)
    }
}

private func installedApps() -> [Location] {
    let fm = FileManager.default
    let roots = [
        URL(filePath: "/Applications"),
        fm.homeDirectoryForCurrentUser.appending(path: "Applications"),
        URL(filePath: "/System/Applications"),
        URL(filePath: "/System/Applications/Utilities"),
    ]
    var seen = Set<URL>()
    var apps: [Location] = []
    for root in roots {
        let contents = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for url in contents where url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            guard seen.insert(url.resolvingSymlinksInPath()).inserted else { continue }
            let title = fm.displayName(atPath: url.path)
            apps.append(Location(title: title.hasSuffix(".app") ? String(title.dropLast(4)) : title,
                                 url: url, icon: "app", usage: nil))
        }
    }
    return apps.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
}
