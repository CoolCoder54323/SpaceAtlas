import AtlasCore
import Foundation
import Observation

/// A small, in-memory reading of the original scan, independent of the folder
/// the user is exploring when the scan finishes.
struct TourSummary {
    let title: String
    let bytes: Int64
    let files: Int
    let folders: Int
    let skipped: Int
    let largestFiles: [ScannedFile]
    let leaders: [(name: String, bytes: Int64)]

    static func reading(_ scan: ScanResult, title: String, largestFiles: [ScannedFile]) -> Self {
        let root = scan.nodes[0]
        let items = root.children.map { scan.nodes[$0] }.filter { $0.allocated > 0 }
        let ranked = items.sorted { lhs, rhs in
            if lhs.allocated == rhs.allocated { return lhs.name < rhs.name }
            return lhs.allocated > rhs.allocated
        }
        let leaders = ranked.prefix(3).map { (name: $0.name, bytes: $0.allocated) }
        return Self(title: title, bytes: root.allocated, files: scan.files,
                    folders: scan.directories, skipped: scan.skipped,
                    largestFiles: largestFiles, leaders: leaders)
    }
}

@MainActor @Observable
final class FirstScanTour {
    enum Step {
        case inactive, launch, ready, measuring, paused, opening
        case live, pinned, inside, waiting, report, creating, files, review, trashed, practiceFailed
    }
    private static let completedKey = "firstScanTourCompleted"
    static let pauseFraction = 0.15
    private let defaults: UserDefaults?
    private(set) var step: Step
    private(set) var summary: TourSummary?
    private(set) var generation = 0
    private(set) var folderName: String?
    private(set) var practice: TourPractice?
    private(set) var practiceError: String?
    private(set) var movingPractice = false
    private(set) var trashedURLs: [URL] = []
    private var scanID: UUID?
    @ObservationIgnored private var resume: AsyncStream<Void>.Continuation?

    init(defaults: UserDefaults? = nil, replay: Bool = false) {
        self.defaults = defaults
        step = replay || defaults?.bool(forKey: Self.completedKey) == false ? .launch : .inactive
    }

    var guidingMap: Bool {
        step == .opening || targetsFolder || step == .inside || step == .waiting || step == .report || practicing
    }
    var practicing: Bool {
        switch step {
        case .creating, .files, .review, .trashed, .practiceFailed: true
        default: false
        }
    }
    var targetsFolder: Bool { step == .live || step == .pinned }
    var isScanPaused: Bool { step == .paused || step == .opening || targetsFolder }
    var readyToReview: Bool { step == .files && practice?.collectedBoth == true }
    var reviewing: Bool { step == .review }
    var holdsOverview: Bool { step == .measuring || step == .paused }

    func replay() {
        reset(to: .launch)
        generation += 1
    }

    func launched() {
        if step == .launch { step = .ready }
    }

    typealias Checkpoint = @Sendable (Int64) async throws -> Void

    func begin(id: UUID, estimate: Int64?) -> Checkpoint? {
        guard step == .ready else { return nil }
        scanID = id
        step = .measuring
        let threshold = max(1, Int64(Double(estimate ?? 0) * Self.pauseFraction))
        return { [weak self] bytes in
            guard bytes >= threshold else { return }
            try Task.checkCancellation()
            let signal = await self?.pause(id: id)
            if let signal {
                // No blocked worker thread. Task cancellation also wakes this iterator.
                for await _ in signal {}
                try Task.checkCancellation()
            }
        }
    }

    private func pause(id: UUID) -> AsyncStream<Void>? {
        guard scanID == id, step == .measuring else { return nil }
        let (signal, continuation) = AsyncStream<Void>.makeStream()
        resume = continuation
        step = .paused
        return signal
    }

    func openingMap() {
        if step == .paused { step = .opening }
    }

    func mapOpened() {
        guard step == .opening else { return }
        step = .live
    }

    func targetFolder(_ name: String?) {
        guard targetsFolder, name != folderName else { return }
        folderName = name
        step = .live
    }

    func pinFolder() {
        if step == .live { step = .pinned }
    }

    func navigated(isAtRoot: Bool) {
        if !isAtRoot && targetsFolder {
            step = .inside
            releaseScan()
        }
        if isAtRoot && step == .inside { showResults() }
    }

    // Small and empty scans may have no folder large enough for a target.
    func showResults() {
        guard targetsFolder || step == .inside else { return }
        step = summary == nil ? .waiting : .report
        releaseScan()
    }

    func openPractice() {
        guard step == .report || step == .practiceFailed else { return }
        step = .creating
        practiceError = nil
        let id = scanID
        Task {
            do {
                let folder = try await Task.detached(priority: .userInitiated) { try TourPracticeFolder() }.value
                guard step == .creating, scanID == id else { return }
                practice = TourPractice(folder: folder)
                step = .files
            } catch {
                guard step == .creating, scanID == id else { return }
                practiceError = "Couldn’t create the practice folder."
                step = .practiceFailed
            }
        }
    }

    func restorePractice(_ item: TrashItem) {
        guard reviewing, !movingPractice else { return }
        practice?.map.collection.removeAll { $0.id == item.id }
        closeReview()
    }

    func openReview() {
        if readyToReview { step = .review }
    }

    func closeReview() {
        if reviewing && !movingPractice { step = .files }
    }

    /// There is no call to trashCollection here. A replay can have real items
    /// staged in that collection, and none should appear in this review.
    func trashPractice() async {
        guard reviewing, !movingPractice, let practice, practice.collectedBoth else { return }
        movingPractice = true
        let folder = practice.folder
        do {
            let destinations = try await Task.detached(priority: .userInitiated) {
                defer { folder.discard() }
                return try folder.moveToTrash()
            }.value
            guard self.practice === practice else { return }
            trashedURLs = destinations
            step = .trashed
        } catch {
            guard self.practice === practice else { return }
            practiceError = "Couldn’t move both samples to Trash. Try a new practice folder."
            step = .practiceFailed
        }
        movingPractice = false
        self.practice = nil
    }

    func measured(_ reading: TourSummary, id: UUID) {
        guard scanID == id else { return }
        summary = reading
        if step == .waiting { step = .report }
    }

    func interrupt() {
        if scanID != nil { reset(to: .ready) }
    }

    func finish() {
        defaults?.set(true, forKey: Self.completedKey)
        reset(to: .inactive)
    }

    private func reset(to next: Step) {
        step = next
        scanID = nil
        summary = nil
        folderName = nil
        trashedURLs = []
        practiceError = nil
        if !movingPractice { practice?.folder.discard() }
        practice = nil
        movingPractice = false
        releaseScan()
    }

    private func releaseScan() {
        resume?.finish()
        resume = nil
    }
}
