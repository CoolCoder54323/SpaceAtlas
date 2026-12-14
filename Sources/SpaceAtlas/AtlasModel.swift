import AppKit
import AtlasCore
import Observation
import os
import SwiftUI

enum NavigationDirection: Equatable, Sendable {
    case forward
    case backward
}

struct NavigationTransition: Equatable, Sendable {
    let generation: Int
    let direction: NavigationDirection
    let anchor: UnitPoint
    let sourceRect: CGRect?

    init(generation: Int, direction: NavigationDirection, anchor: UnitPoint, sourceRect: CGRect? = nil) {
        self.generation = generation
        self.direction = direction
        self.anchor = anchor
        self.sourceRect = sourceRect
    }
}

struct PendingRemovalSummary: Equatable, Sendable {
    let index: Int
    let id: URL
    let name: String
    let fileCount: Int?
    let sizeLabel: String

    var countText: String {
        guard let fileCount else { return name }
        return fileCount == 1 ? "1 file" : "\(fileCount.formatted()) files"
    }
}

enum SizeMetric: String, CaseIterable, Sendable {
    case disk = "On disk"
    case logical = "File size"

    func value(_ node: ScanNode) -> Int64 {
        self == .disk ? node.allocated : node.logical
    }
}

struct Location: Identifiable, Equatable, Sendable {
    static let home = Location(title: "Home", url: FileManager.default.homeDirectoryForCurrentUser,
                               icon: "house", usage: nil)

    let title: String
    let url: URL
    let icon: String
    let usage: VolumeUsage?
    var id: URL { url }
}

struct VolumeUsage: Equatable, Sendable {
    let capacity: Int64
    let free: Int64
    let availableForImportantUsage: Int64?

    init?(url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let capacity = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity,
              capacity > 0 else { return nil }
        self.capacity = Int64(capacity)
        free = Int64(max(0, min(capacity, available)))
        availableForImportantUsage = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    var used: Int64 { capacity - free }
}

struct Notice: Identifiable {
    var id: String { title + message }
    let title: String
    let message: String
}

@MainActor
@Observable
final class AtlasModel {
    private struct Folder: Sendable {
        let url: URL
        let identity: FileIdentity?
        var estimatedBytes: Int64? = nil
    }

    private typealias NavigationIntent = (direction: NavigationDirection, anchor: UnitPoint, sourceRect: CGRect?)

    private struct BrowseDestination {
        let folders: [Folder]
        let transition: NavigationIntent?
    }

    private struct ActiveScan {
        let url: URL
        let path: String
        var view: ScanResult?
        var scannedAt: Date?
        var baseline: ScanResult?
        var hasLiveSizes = false
        var hasFallbackListing = false
        var playsFeedback = true
    }

    private typealias LiveScanContext = (baseline: ScanResult, metric: SizeMetric, hasFallbackListing: Bool)

    private enum FolderAccessEvent: Sendable {
        case skipped(String), denied(String)
    }

    private struct RecentView {
        let url: URL
        let path: String
        let snapshot: FolderSnapshot
        let order: FolderOrder
        var overview: ScanResult?
        var current: Bool
    }

    private final class MeasuredTree: @unchecked Sendable {
        let id = UUID()
        let index: FolderSizeIndex
        let path: String
        let scannedAt: Date
        var changes: FolderChanges

        init(index: FolderSizeIndex, path: String, scannedAt: Date, changes: FolderChanges) {
            self.index = index
            self.path = path
            self.scannedAt = scannedAt
            self.changes = changes
        }
    }

    private struct FolderOrder: Sendable {
        let metric: SizeMetric
        let items: [Int]

        init(metric: SizeMetric, items: [Int]) {
            self.metric = metric
            self.items = items
        }

        init(_ scan: ScanResult, metric: SizeMetric) {
            self.metric = metric
            items = scan.nodes[0].children.sorted { first, second in
                let lhs = scan.nodes[first]
                let rhs = scan.nodes[second]
                let left = metric.value(lhs)
                let right = metric.value(rhs)
                return left == right ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending : left > right
            }
        }
    }

    @ObservationIgnored var feedback: (AtlasCue) -> Void = { _ in }
    var result: ScanResult?
    private(set) var presentedURL: URL?
    private(set) var overviewHierarchy: ScanResult?
    private(set) var navigationTransition = NavigationTransition(generation: 0, direction: .forward, anchor: .center)
    var target: Location?
    private var folders: [Folder] = []
    var selection: Int?
    // Scan snapshots can reorder node indices while this group is open.
    var otherItemNames: Set<String>?
    var showingOtherItems: Bool { otherItemNames != nil }
    var backDestination: URL? { showingOtherItems ? currentURL : folders.dropLast().last?.url }
    var progress: ScanProgress?
    private var estimatedScanBytes: Int64?
    private var showingLiveSizes = false
    var scanning = false
    private(set) var finishingScan = false
    private(set) var refreshingURL: URL?
    private(set) var completedRefresh: UUID?
    private(set) var removedFromMap = Set<URL>()
    private(set) var lastScannedAt: Date?
    private(set) var verified = false
    private(set) var awaitingFirstScan = false
    private(set) var pendingLocationID: URL?
    var metric: SizeMetric = .disk {
        didSet {
            sortItems()
            if let current = pendingRemoval { pendingRemoval = removalSummary(for: current.index) }
        }
    }
    var orderedItems: [Int] = []
    var volumeUsage: VolumeUsage?
    var places: [Location] = []
    var volumes: [Location] = []
    var showPicker = false
    var showPermissions = false
    var showTrends = false
    var showingWelcome = false
    var overviewSidebarVisible = false
    @ObservationIgnored var hasPresentedIntro = false
    private(set) var welcomeScanID: UUID?
    // A panel covers the overview without changing which sidebar it was opened from.
    var overviewIsBase: Bool { showingWelcome || target == nil }
    var onOverview: Bool { overviewIsBase && !showPermissions && !showTrends }
    var showingMap: Bool { !overviewIsBase && !showPicker && !showPermissions && !showTrends }
    var showsSidebar: Bool { !overviewIsBase || overviewSidebarVisible }

    enum Panel { case trends, permissions }

    func openPanel(_ panel: Panel) {
        cancelLocationSelection()
        showTrends = panel == .trends
        showPermissions = panel == .permissions
    }

    func dialShowsScan(_ drive: Location) -> Bool {
        guard target?.id == drive.id else { return false }
        return scanning || (welcomeScanID == scanID && (result != nil || blockedScanURL != nil))
    }

    func replayTour() {
        guard !scanning else { return }
        cancelLocationSelection()
        showPermissions = false
        showTrends = false
        overviewSidebarVisible = false
        showingWelcome = true
        hasPresentedIntro = false
        welcomeScanID = nil
        tour.replay()
    }

    func inspectWelcomeScan() {
        tour.openingMap()
        feedback(.enter)
        welcomeScanID = nil
        showingWelcome = false
        overviewSidebarVisible = false
    }

    let tour: FirstScanTour
    let permissions: FolderPermissions
    private let protectedFolders = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: $0, directoryHint: .isDirectory)
    }
    private var scanAccess: FolderAccess?
    private(set) var blockedScanURL: URL?
    private(set) var selectingFolder = false
    var collection: [TrashItem] = []
    var pendingRemoval: PendingRemovalSummary?
    var showCollection = false
    var movingItems = false
    var notice: Notice?
    var preview: PreviewItem?
    private let cacheDirectory: URL
    private let cache: FolderScanCache
    let trendStore: FolderTrendStore
    private(set) var trendRevision = 0
    private(set) var trendSaveFailed = false

    private func didRecordTrends(success: Bool) {
        trendSaveFailed = !success
        trendRevision += 1
    }

    @ObservationIgnored private var recentViews: [RecentView] = []
    @ObservationIgnored private var monitor: FolderChangeMonitor?
    @ObservationIgnored private var monitoringChanges = false
    @ObservationIgnored private var changedDuringScan = false
    @ObservationIgnored private var changesDuringScan = FolderChanges()
    @ObservationIgnored private var driveIndex: MeasuredTree?
    @ObservationIgnored private var subtreeIndex: MeasuredTree?
    @ObservationIgnored private var overviewWorker: Task<Void, Never>?
    @ObservationIgnored private var cachedRootAccess: (url: URL, revision: Int, access: FolderAccess)?
    @ObservationIgnored var locationLoader: (@Sendable () async -> ([Location], [Location]))?
    // Allows a test to hold the real scanner at the point before its totals are published.
    @ObservationIgnored var beforeScanCompletion: (@Sendable () async -> Void)?
    @ObservationIgnored private var scanWorker: Task<Void, Never>?
    @ObservationIgnored private var locationWorker: Task<Void, Never>?
    @ObservationIgnored private var activeScan: ActiveScan?
    @ObservationIgnored private var browseWorker: Task<Void, Never>?
    @ObservationIgnored private var browseID = UUID()
    @ObservationIgnored private var pendingBrowse: BrowseDestination?
    private(set) var scanID = UUID()

    init(cacheDirectory: URL = URL.cachesDirectory.appending(path: "io.github.coolcoder54323.spaceatlas/Folder Views v1"),
         trendStore: FolderTrendStore = FolderTrendStore(),
         permissions: FolderPermissions = FolderPermissions(),
         tour: FirstScanTour = FirstScanTour()) {
        self.tour = tour
        self.permissions = permissions
        self.cacheDirectory = cacheDirectory
        cache = FolderScanCache(directory: cacheDirectory)
        self.trendStore = trendStore
    }

    private(set) var isPracticeMap = false

    // A self-contained map with its own selection and Collection, without a live
    // scan, filesystem monitor, scan history or a second onboarding walkthrough.
    convenience init(practiceFolder: TourPracticeFolder) {
        self.init()
        let scan = practiceFolder.scan
        isPracticeMap = true
        folders = [Folder(url: scan.rootURL, identity: scan.nodes[0].identity)]
        presentedURL = scan.rootURL
        result = scan
        lastScannedAt = Date()
        verified = true
        sortItems()
    }

    var collectionSize: Int64 { collection.reduce(0) { $0 + $1.allocated } }
    var isAtRoot: Bool { folders.count <= 1 }
    var breadcrumbs: [URL] { folders.map(\.url) }
    // Breadcrumbs describe the current metric, never the estimated scan budget.
    // Use completed ancestor snapshots so navigating the path does no file I/O.
    func breadcrumbSize(_ url: URL) -> String? {
        let node: ScanNode
        let approximate: Bool
        if url == currentURL {
            guard presentedURL == url, !showingListing, let root = result?.nodes.first else { return nil }
            node = root
            approximate = !verified
        } else {
            guard let view = recentViews.last(where: { $0.url == url }),
                  let root = view.snapshot.scan.nodes.first else { return nil }
            node = root
            approximate = !view.current
        }
        let size = formatBytes(metric.value(node))
        return node.incomplete ? size + " partial" : (approximate ? "≈ " : "") + size
    }

    var currentURL: URL? { folders.last?.url }
    var currentTitle: String { currentURL.map(label) ?? "Folder" }
    var scanningCurrentFolder: Bool { scanning && currentURL == activeScan?.url }
    var scanLocationTitle: String? { scanning ? activeScan.map { label($0.url) } : nil }
    var showingPreviousResult: Bool { lastScannedAt != nil && !verified && !showingLiveSizes }
    var showingListing: Bool { result != nil && lastScannedAt == nil && !showingLiveSizes }
    var scanNeedsAccess: Bool {
        guard let currentURL else { return false }
        let measuredURL = presentedURL == currentURL ? result?.rootURL : nil
        return permissions.requested.contains { url in
            Self.contains(currentURL, url) || measuredURL.map { Self.contains($0, url) } == true
        }
    }
    var estimatedBytesRemaining: Int64? {
        guard let estimate = estimatedScanBytes, estimate > (progress?.bytes ?? 0) else { return nil }
        return estimate - (progress?.bytes ?? 0)
    }
    var estimatedScanFraction: Double? {
        guard let estimate = estimatedScanBytes, estimate > 0 else { return nil }
        return min(0.97, Double(progress?.bytes ?? 0) / Double(estimate))
    }

    func loadLocations() async {
        let loaded: ([Location], [Location]) = if let locationLoader {
            await locationLoader()
        } else {
            await Task.detached(priority: .utility) {
                let places: [Location] = [
                    .home,
                    Location(title: "Downloads", url: Location.home.url.appending(path: "Downloads"), icon: "arrow.down.circle", usage: nil),
                    Location(title: "Applications", url: URL(filePath: "/Applications"), icon: "square.grid.2x2", usage: nil),
                ]
                let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsLocalKey]
                let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
                let volumes = mounted.map { url in
                    let values = try? url.resourceValues(forKeys: Set(keys))
                    let icon = values?.volumeIsLocal == false ? "network" : (values?.volumeIsInternal == true ? "internaldrive" : "externaldrive")
                    let data = URL(filePath: "/System/Volumes/Data", directoryHint: .isDirectory)
                    let scanURL = url.path == "/" && FileManager.default.fileExists(atPath: data.path) ? data : url
                    return Location(title: values?.volumeLocalizedName ?? url.lastPathComponent, url: scanURL,
                                    icon: icon, usage: VolumeUsage(url: scanURL))
                }
                return (places, volumes)
            }.value
        }
        if places != loaded.0 { places = loaded.0 }
        if volumes != loaded.1 { volumes = loaded.1 }
    }

    func chooseFolder() {
        cancelLocationSelection()
        showPicker = true
    }

    func browseFolder() {
        selectFolder(scanSelection: true)
    }

    func rememberFolderAccess(_ url: URL) {
        do {
            try permissions.approve(url)
            invalidateViews(affectedBy: nil)
        } catch {
            notice = Notice(title: "Couldn’t save folder access", message: error.localizedDescription)
        }
    }

    func grantFolderAccess(_ folder: URL? = nil) {
        selectFolder(startingAt: folder)
    }

    private func selectFolder(startingAt folder: URL? = nil, scanSelection: Bool = false) {
        guard !selectingFolder else { return }
        selectingFolder = true
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = scanSelection ? "Save & Scan" : "Save Folder"
        panel.message = folder.map { "Choose \($0.lastPathComponent) to remember it for future scans." }
            ?? "Space Atlas will remember this location in Folder Access for future scans."
        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            self.selectingFolder = false
            guard response == .OK, let url = panel.url else { return }
            do {
                try self.permissions.approve(url)
                self.invalidateViews(affectedBy: nil)
                if scanSelection {
                    self.scan(url: url)
                } else if self.affectsCurrentScan(url) {
                    if let blocked = self.blockedScanURL, Self.contains(url, blocked) { self.showPermissions = false }
                    self.rescan()
                }
            } catch {
                self.notice = Notice(title: "Couldn’t save folder access", message: error.localizedDescription)
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleChoice)
        } else {
            panel.begin(completionHandler: handleChoice)
        }
    }

    func forgetFolderAccess(_ approval: FolderPermissions.Approval) {
        permissions.forget(approval.id)
        invalidateViews(affectedBy: nil)
        cachedRootAccess = nil
        scanAccess = nil
        // Forgetting a location should never reopen it and cause a new prompt.
        if affectsCurrentScan(approval.url) {
            if let currentURL, Self.contains(approval.url, currentURL) {
                cancel()
                monitor = nil
                target = nil
                folders = []
                result = nil
                selection = nil
                recentViews.removeAll()
                showingWelcome = true
            } else {
                rescan()
            }
        } else if let currentURL { scanAccess = accessForScope(currentURL) }
    }

    private func affectsCurrentScan(_ url: URL) -> Bool {
        guard let currentURL else { return false }
        return Self.contains(currentURL, url) || Self.contains(url, currentURL)
    }

    private static func contains(_ folder: URL, _ url: URL) -> Bool {
        FolderAccess.contains(FolderAccess.path(folder.standardized.path), FolderAccess.path(url.standardized.path))
    }

    private func boundary(for url: URL) -> URL? {
        if let homeFolder = protectedFolders.first(where: { Self.contains($0, url) }) { return homeFolder }
        let components = url.standardized.pathComponents
        if components.count >= 3, components[1] == "Volumes" {
            return URL(filePath: "/Volumes/" + components[2], directoryHint: .isDirectory)
        }
        return nil
    }

    private func needsAccess(to url: URL, using access: FolderAccess?) -> Bool {
        if permissions.approved.contains(where: {
            (permissions.paused.contains($0.id) || permissions.unavailable.contains($0.id)) && Self.contains($0.url, url)
        }) { return true }
        if permissions.denied.contains(where: { Self.contains($0, url) }) { return true }
        if let boundary = boundary(for: url) {
            return !permissions.hasFullDiskAccess && access?.covers(url, within: boundary) != true
        }
        return permissions.requested.contains { Self.contains($0, url) } && access?.covers(url) != true
    }

    func previewSize(for node: ScanNode, at url: URL, metric: SizeMetric? = nil) -> String? {
        let metric = metric ?? self.metric
        if node.kind == .file { return formatBytes(metric.value(node)) }
        guard node.kind == .directory, let identity = node.identity,
              let tree = measuredTree(covering: url),
              !tree.changes.affects(FolderAccess.path(url.path)),
              let size = tree.index.measuredSize(at: url, identity: identity) else { return nil }
        return formatBytes(metric == .disk ? size.allocated : size.logical)
    }

    func canPeek(at url: URL) -> Bool {
        !MediaLibraryPolicy.contains(url) && !needsAccess(to: url, using: scanAccess)
    }

    func scan(url: URL) {
        start(Location(title: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent,
                       url: url, icon: "folder", usage: nil))
    }

    static let startupDataURL = URL(filePath: "/System/Volumes/Data", directoryHint: .isDirectory)

    /// Highlight the row immediately, keeping the visible folder intact until we
    /// have a ready-to-display map or know that a first scan is needed.
    func selectLocation(_ location: Location) {
        guard pendingLocationID != location.id else { return }
        cancelLocationSelection()
        if pendingBrowse != nil { cancelBrowsing() }
        if target?.id == location.id, isAtRoot, result != nil || scanning || awaitingFirstScan {
            showingWelcome = false
            showPermissions = false
            showTrends = false
            return
        }

        pendingLocationID = location.id
        let access = permissions.access(for: location.url)
        let revision = permissions.revision
        let sizeMetric = metric
        locationWorker = Task.detached(priority: .userInitiated) { [weak self, cache] in
            guard !Task.isCancelled else { return }
            let snapshot = await cache.load(location.url)
            guard !Task.isCancelled else { return }
            let order = snapshot.map { FolderOrder($0.scan, metric: sizeMetric) }
            await self?.applyLocationSelection(location, snapshot: snapshot, order: order,
                                               access: access, revision: revision)
        }
    }

    func cancelLocationSelection() {
        guard locationWorker != nil else { return }
        locationWorker?.cancel()
        locationWorker = nil
        pendingLocationID = nil
    }

    private func applyLocationSelection(_ location: Location, snapshot: FolderSnapshot?, order: FolderOrder?,
                                        access: FolderAccess, revision: Int) {
        guard !Task.isCancelled, pendingLocationID == location.id else { return }
        locationWorker = nil
        pendingLocationID = nil
        cancel(restoringView: false)
        cachedRootAccess = (location.url, revision, access)
        setLocation(location, keepingView: false, snapshot: snapshot, order: order)
        awaitingFirstScan = snapshot == nil
    }

    /// Begin a scan for the currently selected location (from blank prescan state).
    func startScan() {
        awaitingFirstScan = false
        refreshFolder(keepingView: false)
    }

    /// Keep the previous map as a placeholder until the new, uncached measurement arrives.
    func fullRescan() {
        guard !scanning, currentURL != nil else { return }
        showingWelcome = false
        pendingRemoval = nil
        selection = nil
        if !permissions.unavailable.isEmpty { cachedRootAccess = nil }
        if !monitoringChanges, let target { observeChanges(at: target.url) }
        refreshFolder(keepingView: true, mode: .repopulate)
    }

    func start(_ location: Location, fromOverview: Bool = false) {
        let sameFolder = target?.id == location.id && isAtRoot
        setLocation(location, keepingView: sameFolder)
        // Bypass prior snapshots for the dial so opening the live map shows
        // measured tiles as they arrive, even for a previously scanned drive.
        refreshFolder(keepingView: sameFolder && !fromOverview, mode: fromOverview ? .live : .standard)
        if fromOverview {
            welcomeScanID = scanID
            showingWelcome = true
        }
    }

    private func setLocation(_ location: Location, keepingView: Bool, snapshot: FolderSnapshot? = nil,
                             order: FolderOrder? = nil) {
        pendingRemoval = nil
        otherItemNames = nil
        showingWelcome = false
        showPermissions = false
        showTrends = false
        awaitingFirstScan = false
        if cachedRootAccess?.url != location.url { cachedRootAccess = nil }
        target = location
        folders = [Folder(url: location.url, identity: nil)]
        if !keepingView {
            volumeUsage = location.usage
            overviewHierarchy = nil
            selection = nil
            verified = false
            if let snapshot {
                show(snapshot.scan, scannedAt: snapshot.verifiedAt, for: scanID,
                     order: order, presentedURL: location.url)
            } else {
                result = nil
                presentedURL = nil
                lastScannedAt = nil
                orderedItems = []
            }
        }
        recentViews.removeAll()
        let oldDrive = driveIndex
        let oldSubtree = subtreeIndex
        driveIndex = nil
        subtreeIndex = nil
        if oldDrive != nil || oldSubtree != nil {
            Task.detached(priority: .utility) { _ = (oldDrive, oldSubtree) }
        }
        scanAccess = accessForScope(location.url)
        observeChanges(at: location.url)
    }

    private func observeChanges(at url: URL) {
        monitor = FolderChangeMonitor(root: url, cacheDirectory: cacheDirectory) { [weak self] paths in
            guard let self else { return }
            if paths == nil { self.monitoringChanges = false }
            self.invalidateViews(affectedBy: paths)
        }
        monitoringChanges = monitor != nil
    }

    private func accessForScope(_ url: URL) -> FolderAccess {
        let revision = permissions.revision
        let rootURL = target?.url ?? url
        if let cached = cachedRootAccess, cached.revision == revision, Self.contains(cached.url, url) {
            return cached.access
        }
        let access = permissions.access(for: rootURL)
        cachedRootAccess = (url: rootURL, revision: revision, access: access)
        return access
    }

    private func visitFolder(direction: NavigationDirection, anchor: UnitPoint,
                             sourceRect: CGRect?, nextFolders: [Folder]) {
        guard let folder = nextFolders.last else { return }
        cancelLocationSelection()
        pendingRemoval = nil
        let transition: NavigationIntent = (direction, anchor, sourceRect)
        blockedScanURL = nil
        if !scanning { finishingScan = false }
        if let activeScan, activeScan.url == folder.url, activeScan.view != nil {
            cancelBrowsing()
            folders = nextFolders
            presentScanView(transition: transition)
            return
        }
        if let index = recentViews.firstIndex(where: { view in
            view.url == folder.url && (folder.identity.map { identity in
                view.snapshot.scan.nodes[0].identity?.isSameFile(as: identity) == true
            } ?? true)
        }) {
            cancelBrowsing()
            folders = nextFolders
            let view = recentViews.remove(at: index)
            recentViews.append(view)
            showingLiveSizes = false
            show(view.snapshot.scan, scannedAt: view.snapshot.verifiedAt, for: scanID, order: view.order,
                 presentedURL: folder.url, overview: view.overview, transition: transition)
            verified = monitoringChanges && view.current
            if view.overview == nil { prepareOverview(for: folder) }
            return
        }
        loadBrowseDestination(BrowseDestination(folders: nextFolders, transition: transition))
    }

    private func cancelBrowsing() {
        browseID = UUID()
        pendingBrowse = nil
        browseWorker?.cancel()
        browseWorker = nil
        overviewWorker?.cancel()
        overviewWorker = nil
    }

    private func loadBrowseDestination(_ destination: BrowseDestination) {
        guard let folder = destination.folders.last else { return }
        // A browse request reads a single directory. Cancelling it never cancels the measurement.
        cancelBrowsing()
        pendingBrowse = destination
        let id = browseID
        let tree = measuredTree(covering: folder.url)
        let access = accessForScope(folder.url)
        scanAccess = access
        let sizeMetric = metric
        browseWorker = Task.detached(priority: .userInitiated) { [weak self, cache, access] in
            defer { withExtendedLifetime(access) {} }
            do {
                let indexed = try tree?.index.browsingView(at: folder.url, expectedDirectory: folder.identity)
                let cached = indexed == nil ? await cache.load(folder.url, expectedDirectory: folder.identity) : nil
                try Task.checkCancellation()
                let scan = try indexed?.scan ?? cached?.scan ?? DiskScanner.listFolder(folder.url, expectedDirectory: folder.identity)
                let snapshot = cached ?? (indexed != nil ? tree.map { FolderSnapshot(scan: scan, verifiedAt: $0.scannedAt) } : nil)
                let order = FolderOrder(scan, metric: sizeMetric)
                let overview = try? tree?.index.overview(at: scan.rootURL, expectedDirectory: folder.identity)
                try Task.checkCancellation()
                await self?.finishBrowsing(scan, snapshot: snapshot, order: order, overview: overview,
                                          matchingTree: indexed?.matchesMeasurement == true ? tree?.id : nil, for: id)
            } catch is CancellationError {
                return
            } catch {
                await self?.failBrowsing(folder, error: error, for: id)
            }
        }
    }

    private func finishBrowsing(_ scan: ScanResult, snapshot: FolderSnapshot?, order: FolderOrder,
                                overview: ScanResult?, matchingTree: UUID?, for id: UUID) {
        guard browseID == id, let destination = pendingBrowse, let folder = destination.folders.last else { return }
        pendingBrowse = nil
        browseWorker = nil
        folders = destination.folders
        showingLiveSizes = false
        verified = false
        if let matchingTree, let tree = measuredTree(covering: folder.url), tree.id == matchingTree {
            verified = monitoringChanges && !tree.changes.affects(FolderAccess.path(scan.rootURL.path))
        }
        show(scan, scannedAt: snapshot?.verifiedAt, for: scanID, order: order,
             presentedURL: folder.url, overview: overview, transition: destination.transition)
        if let snapshot { saveRecentView(snapshot, order: order, overview: overview, url: folder.url, current: verified) }
    }

    private func failBrowsing(_ folder: Folder, error: Error, for id: UUID) {
        guard browseID == id else { return }
        pendingBrowse = nil
        browseWorker = nil
        feedback(.caution)
        if (error as? ScanFailure)?.isPermissionDenied == true { permissions.recordDenial(at: folder.url) }
        notice = Notice(title: "Couldn’t open \(label(folder.url))", message: error.localizedDescription)
    }

    private func invalidateViews(affectedBy paths: [String]?) {
        func overlaps(_ path: String) -> Bool {
            paths?.contains { FolderChanges.overlaps(path, $0) } ?? true
        }
        for index in recentViews.indices where recentViews[index].current && overlaps(recentViews[index].path) {
            recentViews[index].current = false
        }
        if let path = driveIndex?.path { driveIndex?.changes.record(paths, under: path) }
        if let path = subtreeIndex?.path { subtreeIndex?.changes.record(paths, under: path) }
        if let activeScan, overlaps(activeScan.path) {
            changedDuringScan = true
            changesDuringScan.record(paths, under: activeScan.path)
        }
        if let currentURL {
            let path = result.map { FolderAccess.path($0.rootURL.path) } ?? FolderAccess.path(currentURL.path)
            if overlaps(path) { verified = false }
        }
    }

    private func measuredTree(covering url: URL) -> MeasuredTree? {
        let path = FolderAccess.path(url.path)
        if let subtreeIndex, FolderAccess.contains(subtreeIndex.path, path) { return subtreeIndex }
        return driveIndex
    }

    private func prepareOverview(for folder: Folder) {
        overviewWorker?.cancel()
        guard let tree = measuredTree(covering: folder.url) else { return }
        let source = result?.rootURL ?? folder.url
        let id = browseID
        overviewWorker = Task.detached(priority: .utility) { [weak self] in
            let overview = try? tree.index.overview(at: source, expectedDirectory: folder.identity)
            guard !Task.isCancelled else { return }
            await self?.showOverview(overview, for: id)
        }
    }

    private func showOverview(_ overview: ScanResult?, for id: UUID) {
        guard browseID == id else { return }
        overviewHierarchy = overview
        if let overview, let url = presentedURL, let idx = recentViews.lastIndex(where: { $0.url == url }) {
            recentViews[idx].overview = overview
        }
    }

    // Both live scans and Full Refresh bypass the cache. Only Full Refresh
    // dims the old map and animates the replacement when measurement finishes.
    private enum ScanMode { case standard, live, repopulate }

    private func refreshFolder(keepingView: Bool, mode: ScanMode = .standard, playsFeedback: Bool = true) {
        awaitingFirstScan = false
        guard let folder = folders.last else { return }
        cancel(restoringView: keepingView)
        refreshingURL = mode == .repopulate ? folder.url : nil
        let id = scanID
        let buildsDriveIndex = isAtRoot
        let measureVolume = buildsDriveIndex && target?.usage != nil
        if !keepingView {
            result = nil
            presentedURL = nil
            overviewHierarchy = nil
            lastScannedAt = nil
            selection = nil
            orderedItems = []
        }
        verified = false
        let access = accessForScope(folder.url)
        scanAccess = access
        // Explicit scans go through macOS, not our bookmark or denial history. During broad
        // scans, skip unapproved promptable roots to avoid a series of unrelated prompts.
        var exclusions = Set(protectedFolders.compactMap { url -> String? in
            guard !Self.contains(url, folder.url), Self.contains(folder.url, url),
                  !permissions.hasFullDiskAccess, !access.covers(url, within: url) else { return nil }
            return FolderAccess.path(url.path)
        })
        let savedPaths = Set(permissions.approved.map { FolderAccess.path($0.url.path) })
        for saved in permissions.approved where permissions.paused.contains(saved.id) ||
            permissions.unavailable.contains(saved.id) {
            if Self.contains(folder.url, saved.url), !Self.contains(saved.url, folder.url) {
                exclusions.insert(FolderAccess.path(saved.url.path))
            }
        }
        let excludedPaths = exclusions
        let protectedPaths = Set(protectedFolders.map { FolderAccess.path($0.path) })
        let lastTotal = presentedURL == folder.url ? lastScannedAt.flatMap { _ in result?.nodes.first?.allocated } : nil
        estimatedScanBytes = [lastTotal, folder.estimatedBytes, measureVolume ? volumeUsage?.used : nil]
            .compactMap { $0 }.first { $0 > 0 }
        let checkpoint = mode == .live ? tour.begin(id: id, estimate: estimatedScanBytes) : nil
        let scanTitle = label(folder.url)
        let needsView = presentedURL != folder.url || result == nil
        let displayedScannedAt = needsView ? nil : lastScannedAt
        let physicalScopePath = FolderAccess.path(folder.url.resolvingSymlinksInPath().path)
        activeScan = ActiveScan(url: folder.url, path: physicalScopePath,
                                view: needsView ? nil : result, scannedAt: displayedScannedAt,
                                playsFeedback: playsFeedback)
        scanning = true
        if playsFeedback { feedback(.scan) }
        let sizeMetric = metric
        // Give interactive navigation priority over measurement.
        scanWorker = Task.detached(priority: .medium) { [weak self, cache, trendStore, access, beforeScanCompletion] in
            defer { withExtendedLifetime(access) {} }
            guard !Task.isCancelled else { return }
            let (requests, requestUpdates) = AsyncStream<FolderAccessEvent>.makeStream()
            defer { requestUpdates.finish() }
            let permissionReader = Task {
                var skipped: Set<URL> = []
                var blocked: Set<URL> = []
                for await event in requests {
                    switch event {
                    case .skipped(let path): skipped.insert(URL(filePath: path, directoryHint: .isDirectory))
                    case .denied(let path): blocked.insert(URL(filePath: path, directoryHint: .isDirectory))
                    }
                }
                return (skipped, blocked)
            }
            do {
                let previous = needsView && mode == .standard ? await cache.load(folder.url, expectedDirectory: folder.identity) : nil
                try Task.checkCancellation()
                if let previous {
                    let order = FolderOrder(previous.scan, metric: sizeMetric)
                    await self?.showSavedScan(previous, order: order, presentedURL: folder.url, for: id)
                }
                let (updates, continuation) = AsyncStream<ScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
                defer { continuation.finish() }
                let presentProgress: @Sendable (ScanProgress) async -> Void = { [weak self] update in
                    guard !Task.isCancelled, let self else { return }
                    var context = await self.prepareProgress(update, for: id)
                    while let current = context, let snapshot = update.snapshot, !Task.isCancelled {
                        let view = snapshot.includingUnmeasuredEntries(from: current.baseline)
                        let order = FolderOrder(view, metric: current.metric)
                        context = await self.presentLiveScan(view, order: order, context: current, update: update, for: id)
                    }
                }
                let reader = Task {
                    for await update in updates { await presentProgress(update) }
                }
                // Guided snapshots must land before the checkpoint can expose the
                // dial. A buffered update could otherwise reflow the clickable map.
                let guidedProgress: (@Sendable (ScanProgress) async throws -> Void)?
                if let checkpoint {
                    guidedProgress = { update in
                        await presentProgress(update)
                        try await checkpoint(update.bytes)
                    }
                } else {
                    guidedProgress = nil
                }
                let shouldEnter: @Sendable (String) -> Bool = { path in
                    let path = FolderAccess.path(path)
                    guard excludedPaths.contains(path) else { return true }
                    requestUpdates.yield(.skipped(path))
                    return false
                }
                let accessDenied: @Sendable (String) -> Void = { path in
                    let path = FolderAccess.path(path)
                    // Surface actionable children and protected roots rather than every inaccessible system subdirectory.
                    if path == physicalScopePath || savedPaths.contains(path) || protectedPaths.contains(path) ||
                        FolderAccess.path((path as NSString).deletingLastPathComponent) == physicalScopePath ||
                        FolderPermissions.requirement(for: URL(filePath: path, directoryHint: .isDirectory)) == .fullDiskAccess &&
                        FolderPermissions.requirement(for: URL(filePath: (path as NSString).deletingLastPathComponent, directoryHint: .isDirectory)) != .fullDiskAccess {
                        requestUpdates.yield(.denied(path))
                    }
                }
                let showFallbackListing: @Sendable (ScanResult) async -> Void = { [weak self] listing in
                    let order = FolderOrder(listing, metric: sizeMetric)
                    await self?.showScanListing(listing, order: order, presentedURL: folder.url, for: id)
                }
                let measurement = try await DiskScanner.measureFolder(
                    folder.url, expectedDirectory: folder.identity,
                    shouldEnterFolder: excludedPaths.isEmpty ? nil : shouldEnter, onAccessDenied: accessDenied,
                    includeProgressSnapshots: checkpoint != nil || (displayedScannedAt == nil && previous == nil),
                    onFallbackListing: needsView && previous == nil ? showFallbackListing : nil,
                    captureLargestFiles: checkpoint != nil, checkpoint: guidedProgress
                ) {
                    if checkpoint == nil { continuation.yield($0) }
                }
                continuation.finish()
                requestUpdates.finish()
                await reader.value
                let (skipped, blocked) = await permissionReader.value
                await beforeScanCompletion?()
                try Task.checkCancellation()
                if blocked.contains(URL(filePath: physicalScopePath, directoryHint: .isDirectory)) {
                    await self?.blockScan(at: folder.url, for: id)
                    return
                }
                // Very short scans or a volume with little readable data can finish
                // before a progress batch crosses the estimated threshold.
                if let checkpoint {
                    if await self?.tour.step == .measuring {
                        let scan = measurement.scan
                        await presentProgress(ScanProgress(entries: scan.files + scan.directories, bytes: scan.nodes[0].allocated,
                                                           snapshot: scan))
                    }
                    try await checkpoint(.max)
                    let summary = TourSummary.reading(measurement.scan, title: scanTitle,
                                                      largestFiles: measurement.index?.largestFiles ?? [])
                    await self?.tour.measured(summary, id: id)
                }
                let scan = measurement.scan
                let snapshot = FolderSnapshot(scan: scan)
                let order = FolderOrder(scan, metric: sizeMetric)
                let usage = measureVolume ? VolumeUsage(url: scan.rootURL) : nil
                let overview = try? measurement.index?.overview(at: scan.rootURL, expectedDirectory: folder.identity)
                if await self?.finish(snapshot, order: order, usage: usage, index: measurement.index,
                                      overview: overview, buildsDriveIndex: buildsDriveIndex,
                                      skipped: skipped, blocked: blocked, presentedURL: folder.url, for: id) == true {
                    do {
                        try await trendStore.record(snapshot, index: measurement.index)
                        await self?.didRecordTrends(success: true)
                    } catch {
                        await self?.didRecordTrends(success: false)
                    }
                    try? await cache.save(snapshot)
                }
            } catch is CancellationError {
                return
            } catch {
                await self?.failScan(error, at: folder.url, for: id)
            }
        }
    }

    private func showSavedScan(_ snapshot: FolderSnapshot, order: FolderOrder, presentedURL url: URL, for id: UUID) {
        guard scanID == id, activeScan?.url == url else { return }
        if snapshot.scan.nodes[0].allocated > 0 { estimatedScanBytes = snapshot.scan.nodes[0].allocated }
        activeScan?.view = snapshot.scan
        activeScan?.scannedAt = snapshot.verifiedAt
        presentScanView(order: order)
    }

    private func showScanListing(_ listing: ScanResult, order: FolderOrder, presentedURL url: URL, for id: UUID) {
        guard scanID == id, let activeScan, activeScan.url == url, !activeScan.hasLiveSizes else { return }
        self.activeScan?.view = listing
        self.activeScan?.hasFallbackListing = true
        presentScanView(order: order)
    }

    private func prepareProgress(_ update: ScanProgress, for id: UUID) -> LiveScanContext? {
        guard scanID == id, scanning, !Task.isCancelled else { return nil }
        // A recheck keeps the previous complete sizes on screen until it finishes.
        guard let activeScan, activeScan.scannedAt == nil, let snapshot = update.snapshot else {
            progress = update
            return nil
        }
        return liveScanContext(activeScan, snapshot: snapshot)
    }

    private func liveScanContext(_ scan: ActiveScan, snapshot: ScanResult) -> LiveScanContext {
        (scan.baseline ?? scan.view ?? snapshot, metric, scan.hasFallbackListing)
    }

    private func presentLiveScan(_ view: ScanResult, order: FolderOrder, context: LiveScanContext,
                                 update: ScanProgress, for id: UUID) -> LiveScanContext? {
        guard scanID == id, scanning, !Task.isCancelled, var activeScan, activeScan.scannedAt == nil,
              let snapshot = update.snapshot else { return nil }
        if context.metric != metric || context.hasFallbackListing != activeScan.hasFallbackListing {
            return liveScanContext(activeScan, snapshot: snapshot)
        }
        // Keep partial measurements even while browsing a child folder.
        activeScan.baseline = context.baseline
        activeScan.hasLiveSizes = true
        activeScan.view = view
        self.activeScan = activeScan
        progress = update
        presentScanView(order: order)
        return nil
    }

    private func presentScanView(order: FolderOrder? = nil, transition: NavigationIntent? = nil) {
        guard let activeScan, currentURL == activeScan.url, let view = activeScan.view else { return }
        showingLiveSizes = activeScan.hasLiveSizes
        verified = false
        show(view, scannedAt: activeScan.scannedAt, for: scanID, order: order,
             presentedURL: activeScan.url, transition: transition)
    }

    private func restoreViewBeforeLiveScan() {
        guard showingLiveSizes, let activeScan, currentURL == activeScan.url,
              let baseline = activeScan.baseline else { return }
        showingLiveSizes = false
        show(baseline, scannedAt: activeScan.scannedAt, for: scanID, presentedURL: activeScan.url)
    }

    private func show(_ scan: ScanResult, scannedAt: Date?, for id: UUID, order: FolderOrder? = nil,
                      presentedURL url: URL? = nil, overview: ScanResult? = nil,
                      transition: NavigationIntent? = nil) {
        guard scanID == id else { return }
        let targetURL = url ?? presentedURL ?? currentURL ?? scan.rootURL
        let previous = selection.flatMap { result?.nodes[$0] }
        let sameRoot = result?.rootURL == scan.rootURL && presentedURL == targetURL
        if !sameRoot { otherItemNames = nil }
        if let transition, !sameRoot {
            feedback(transition.direction == .forward ? .enter : .back)
            navigationTransition = NavigationTransition(
                generation: navigationTransition.generation + 1,
                direction: transition.direction,
                anchor: transition.anchor,
                sourceRect: transition.sourceRect
            )
            overviewHierarchy = overview
        } else if let overview {
            overviewHierarchy = overview
        }
        result = scan
        presentedURL = targetURL
        lastScannedAt = scannedAt
        selection = sameRoot ? previous.flatMap { item in
            guard let identity = item.identity else { return nil }
            return scan.nodes[0].children.first {
                let updated = scan.nodes[$0]
                return updated.name == item.name && updated.identity?.isSameFile(as: identity) == true
            }
        } : nil
        if let order, order.metric == metric { orderedItems = order.items } else { sortItems() }
        if transition != nil { tour.navigated(isAtRoot: isAtRoot) }
    }

    private func finish(_ snapshot: FolderSnapshot, order: FolderOrder, usage: VolumeUsage?, index: FolderSizeIndex?,
                        overview: ScanResult?, buildsDriveIndex: Bool, skipped: Set<URL>, blocked: Set<URL>,
                        presentedURL url: URL, for id: UUID) -> Bool {
        guard scanID == id else { return false }
        let scanIsVisible = currentURL == url
        if refreshingURL == url && scanIsVisible { completedRefresh = id }
        refreshingURL = nil
        removedFromMap.removeAll()
        let descendantIsVisible = !scanIsVisible && folders.contains { $0.url == url }
        let destination = pendingBrowse ?? (descendantIsVisible ? BrowseDestination(folders: folders, transition: nil) : nil)
        if activeScan?.playsFeedback == true, scanIsVisible || descendantIsVisible,
           showingMap || welcomeScanID == id {
            feedback(completedRefresh == id ? .refresh : .complete)
        }
        let scanIsCurrent = !changedDuringScan
        activeScan = nil
        scanning = false
        awaitingFirstScan = false
        scanWorker = nil
        finishingScan = scanIsVisible || descendantIsVisible
        if let index {
            let path = FolderAccess.path(snapshot.scan.rootURL.path)
            // Fresh measurements replace indexed totals for all their descendants.
            recentViews.removeAll { FolderAccess.contains(path, $0.path) }
            let tree = MeasuredTree(index: index, path: path, scannedAt: snapshot.verifiedAt, changes: changesDuringScan)
            if buildsDriveIndex {
                let old = (driveIndex, subtreeIndex)
                driveIndex = tree
                subtreeIndex = nil
                Task.detached(priority: .utility) { _ = old }
            } else {
                let old = subtreeIndex
                subtreeIndex = tree
                if let old { Task.detached(priority: .utility) { _ = old } }
            }
        }
        if scanIsVisible {
            showingLiveSizes = false
            verified = scanIsCurrent
            show(snapshot.scan, scannedAt: snapshot.verifiedAt, for: id, order: order,
                 presentedURL: url, overview: overview)
            if overview == nil, let folder = folders.last { prepareOverview(for: folder) }
        }
        saveRecentView(snapshot, order: order, overview: overview, url: url, current: scanIsCurrent)
        if !Self.contains(url, snapshot.scan.rootURL) { permissions.markAccessible(at: url) }
        permissions.replaceScanIssues(in: snapshot.scan.rootURL, skipped: skipped, blocked: blocked)
        if let usage { volumeUsage = usage }
        // Adopt the finished index in place, or finish an in-flight drill with it.
        if let destination { loadBrowseDestination(destination) }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self, scanID == id else { return }
            finishingScan = false
        }
        return true
    }

    private func saveRecentView(_ snapshot: FolderSnapshot, order: FolderOrder, overview: ScanResult?, url: URL, current: Bool) {
        recentViews.removeAll { $0.url == url }
        let savedOrder = order.metric == metric ? order : FolderOrder(snapshot.scan, metric: metric)
        recentViews.append(RecentView(url: url, path: FolderAccess.path(snapshot.scan.rootURL.path), snapshot: snapshot,
                                      order: savedOrder, overview: overview, current: current))
        while recentViews.count > 16 || (recentViews.count > 1 &&
            recentViews.reduce(0, { $0 + $1.snapshot.scan.nodes.count }) > 100_000) {
            recentViews.removeFirst()
        }
    }

    private func failScan(_ error: Error, at url: URL, for id: UUID) {
        guard scanID == id else { return }
        tour.interrupt()
        if (error as? ScanFailure)?.isPermissionDenied == true {
            blockScan(at: url, for: id)
        } else {
            if activeScan?.playsFeedback == true { feedback(.caution) }
            restoreViewBeforeLiveScan()
            refreshingURL = nil
            activeScan = nil
            scanning = false
            scanWorker = nil
            notice = Notice(title: "Couldn’t scan \(label(url))", message: error.localizedDescription)
        }
    }

    private func blockScan(at url: URL, for id: UUID) {
        guard scanID == id else { return }
        if activeScan?.playsFeedback == true { feedback(.caution) }
        restoreViewBeforeLiveScan()
        refreshingURL = nil
        activeScan = nil
        scanning = false
        scanWorker = nil
        tour.interrupt()
        permissions.recordDenial(at: url)
        if currentURL == url { blockedScanURL = url }
    }

    func refreshPermissionStatus(retryOnChange: Bool = false) {
        let changed = permissions.refreshAccess(recheckingTracked: false)
        if changed {
            invalidateViews(affectedBy: nil)
            if retryOnChange && !scanning && (blockedScanURL != nil || scanNeedsAccess) { rescan(playsFeedback: false) }
        }
    }

    func cancel() {
        if scanning { feedback(.cancel) }
        cancel(restoringView: true)
    }

    private func cancel(restoringView: Bool) {
        cancelLocationSelection()
        if restoringView { restoreViewBeforeLiveScan() }
        showingLiveSizes = false
        blockedScanURL = nil
        refreshingURL = nil
        scanID = UUID()
        changedDuringScan = false
        changesDuringScan = FolderChanges()
        scanWorker?.cancel()
        tour.interrupt()
        scanWorker = nil
        activeScan = nil
        cancelBrowsing()
        scanning = false
        finishingScan = false
        progress = nil
    }

    func rescan() { rescan(playsFeedback: true) }

    private func rescan(playsFeedback: Bool) {
        showingWelcome = false
        if !permissions.unavailable.isEmpty { cachedRootAccess = nil }
        if !monitoringChanges, let target { observeChanges(at: target.url) }
        refreshFolder(keepingView: true, playsFeedback: playsFeedback)
    }

    func go(to url: URL, anchor: UnitPoint = .center, sourceRect: CGRect? = nil) {
        guard let index = folders.firstIndex(where: { $0.url == url }), index < folders.count - 1 else { return }
        var next = folders
        next.removeSubrange((index + 1)...)
        visitFolder(direction: .backward, anchor: anchor, sourceRect: sourceRect, nextFolders: next)
    }

    func goUp() {
        goUp(anchor: .center)
    }

    func goUp(anchor: UnitPoint, sourceRect: CGRect? = nil) {
        if showingOtherItems {
            otherItemNames = nil
            feedback(.back)
            return
        }
        if !isAtRoot { go(to: folders[folders.count - 2].url, anchor: anchor, sourceRect: sourceRect) }
    }

    func select(_ index: Int) {
        guard let result, result.nodes.indices.contains(index), result.nodes[index].parent == 0 else { return }
        selection = index
    }

    func label(_ url: URL) -> String {
        url == target?.url ? target?.title ?? "/" : url.lastPathComponent
    }

    private func sortItems() {
        guard let result else { return }
        orderedItems = FolderOrder(result, metric: metric).items
    }

    func open(_ index: Int, anchor: UnitPoint = .center, sourceRect: CGRect? = nil) {
        guard let result, result.nodes.indices.contains(index), let identity = result.nodes[index].identity else { return }
        let url = result.url(for: index)
        if result.nodes[index].kind == .directory {
            let estimate = verified || showingPreviousResult ? result.nodes[index].allocated : nil
            var next = folders
            next.append(Folder(url: url, identity: identity, estimatedBytes: estimate))
            visitFolder(direction: .forward, anchor: anchor, sourceRect: sourceRect, nextFolders: next)
        } else if result.nodes[index].kind == .file {
            showPreview(for: index)
        }
    }

    func showPreview(for index: Int) {
        guard let result, result.nodes.indices.contains(index) else { return }
        let node = result.nodes[index]
        guard node.kind == .file || node.kind == .directory, let identity = node.identity else { return }
        let url = result.url(for: index)
        if node.kind == .file, !verified, !identity.matches(url) {
            notice = Notice(title: "File changed", message: "Rescan to update this folder’s listing.")
            return
        }
        feedback(.preview)
        let root = result.nodes[0]
        let total = verified && !root.incomplete ? metric.value(root) : nil
        preview = PreviewItem(url: url, identity: identity, index: index, metric: metric,
                              countedBytes: metric.value(node), folderBytes: total,
                              isDirectory: node.kind == .directory)
    }

    func openOverviewFolder(_ index: Int, anchor: UnitPoint = .center, sourceRect: CGRect? = nil) {
        guard let overview = overviewHierarchy, overview.rootURL == result?.rootURL,
              index > 0, overview.nodes.indices.contains(index) else { return }
        var chain: [Folder] = []
        var cursor = index
        while let parent = overview.nodes[cursor].parent {
            let node = overview.nodes[cursor]
            guard node.kind == .directory, let identity = node.identity else { return }
            chain.append(Folder(url: overview.url(for: cursor), identity: identity, estimatedBytes: node.allocated))
            cursor = parent
        }
        var next = folders
        next.append(contentsOf: chain.reversed())
        visitFolder(direction: .forward, anchor: anchor, sourceRect: sourceRect, nextFolders: next)
    }

    func reveal(_ index: Int) {
        guard let result, result.nodes.indices.contains(index), result.nodes[index].identity != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([result.url(for: index)])
    }

    func candidate(_ index: Int) -> TrashItem? {
        guard verified, let result, result.nodes.indices.contains(index) else { return nil }
        return TrashItem(scan: result, index: index)
    }

    func isCollected(_ item: TrashItem) -> Bool {
        collection.contains { $0.id == item.id || $0.contains(item) }
    }

    func removalSummary(for index: Int) -> PendingRemovalSummary? {
        guard let result, result.nodes.indices.contains(index),
              let candidate = candidate(index) else { return nil }
        let node = result.nodes[index]
        let fileCount: Int?
        if node.kind == .file || node.kind == .link {
            fileCount = 1
        } else if node.kind == .directory, let identity = node.identity {
            let url = result.url(for: index)
            if let tree = measuredTree(covering: url),
               !tree.changes.affects(FolderAccess.path(url.path)),
               let measured = tree.index.measuredFileCount(at: url, identity: identity) {
                fileCount = measured
            } else {
                fileCount = nil
            }
        } else {
            fileCount = nil
        }
        return PendingRemovalSummary(
            index: index,
            id: candidate.id,
            name: node.name,
            fileCount: fileCount,
            sizeLabel: formatBytes(metric.value(node))
        )
    }

    func stage(_ index: Int, launch: ((URL) -> Void)? = nil) {
        guard !movingItems, !showCollection, let result, result.nodes.indices.contains(index) else { return }
        let item = candidate(index) ?? TrashItem(scan: result, index: index)
        guard let item, !isCollected(item) else { return }
        if pendingRemoval?.id == item.id { pendingRemoval = nil }
        collection.removeAll { item.contains($0) }
        collection.append(item)
        if selection == index { selection = nil }
        if let launch { launch(item.id) } else { feedback(.collect) }
    }

    func trashCollection() {
        let items = collection
        guard !items.isEmpty, !movingItems else { return }
        let access = items.map { permissions.access(for: $0.id) }
        let available = zip(items, access).map { !needsAccess(to: $0.0.id, using: $0.1) }
        movingItems = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                var done = Set<URL>()
                var problems: [String] = []
                defer { withExtendedLifetime(access) {} }
                for (item, canAccess) in zip(items, available) {
                    guard canAccess else {
                        problems.append("\(item.name) — Folder access is required.")
                        continue
                    }
                    do {
                        try item.moveToTrash()
                        done.insert(item.id)
                    } catch {
                        problems.append("\(item.name) — \(error.localizedDescription)")
                    }
                }
                return (done, problems)
            }.value
            collection.removeAll { outcome.0.contains($0.id) }
            showCollection = false
            movingItems = false
            feedback(outcome.1.isEmpty ? .trash : .caution)
            if outcome.1.isEmpty {
                let quantity = outcome.0.count
                notice = Notice(title: "Moved to Trash", message: "\(quantity) \(quantity == 1 ? "item" : "items") moved to Trash.")
            } else {
                let shown = outcome.1.prefix(5).joined(separator: "\n")
                let rest = outcome.1.count - 5
                notice = Notice(title: "Some items stayed in place", message: rest > 0 ? "\(shown)\n\(rest) more items failed." : shown)
            }
            if !outcome.0.isEmpty {
                invalidateViews(affectedBy: outcome.0.map { FolderAccess.path($0.path) })
                // Prevent a successfully trashed tile flashing back from the previous scan.
                removedFromMap.formUnion(outcome.0)
                rescan(playsFeedback: false)
            }
        }
    }
}

private enum ByteFormatCache {
    struct State: @unchecked Sendable {
        let formatter: ByteCountFormatter = {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter
        }()
        var strings: [Int64: String] = [:]
    }

    static let lock = OSAllocatedUnfairLock(initialState: State())
}

func formatBytes(_ value: Int64) -> String {
    ByteFormatCache.lock.withLock { state in
        if let cached = state.strings[value] { return cached }
        let formatted = state.formatter.string(fromByteCount: value)
        if state.strings.count > 2048 { state.strings.removeAll(keepingCapacity: true) }
        state.strings[value] = formatted
        return formatted
    }
}
