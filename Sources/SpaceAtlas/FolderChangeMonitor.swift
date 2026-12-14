import AtlasCore
import CoreServices
import Foundation

struct FolderChanges: Sendable {
    private var paths: Set<String>? = []

    static func overlaps(_ first: String, _ second: String) -> Bool {
        FolderAccess.contains(first, second) || FolderAccess.contains(second, first)
    }

    func affects(_ path: String) -> Bool {
        paths?.contains { Self.overlaps(path, $0) } ?? true
    }

    mutating func record(_ changes: [String]?, under path: String) {
        guard let changes else { paths = nil; return }
        paths?.formUnion(changes.filter { Self.overlaps(path, $0) })
        if (paths?.count ?? 0) > 4096 { paths = nil }
    }
}

/// A live stream for the selected scan root. Missing events invalidate the whole session.
final class FolderChangeMonitor {
    private final class Handler: Sendable {
        let update: @MainActor @Sendable ([String]?) -> Void
        init(_ update: @escaping @MainActor @Sendable ([String]?) -> Void) { self.update = update }
    }

    private let stream: FSEventStreamRef
    private let handler: Handler
    let path: String

    init?(root: URL, cacheDirectory: URL, update: @escaping @MainActor @Sendable ([String]?) -> Void) {
        guard (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        let cachePath = FolderAccess.path(cacheDirectory.path)
        let root = root.resolvingSymlinksInPath()
        let watchesCache = FolderAccess.contains(cachePath, FolderAccess.path(root.path))
        let handler = Handler { paths in
            // Writing the app's snapshots must not trigger another scan of the drive.
            update(watchesCache ? paths : paths?.filter { !FolderAccess.contains(cachePath, $0) })
        }
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(handler).toOpaque()
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            let changes = Unmanaged<NSArray>.fromOpaque(paths).takeUnretainedValue()
            let lostEvents = kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagRootChanged
            let affected: [String]? = (0..<count).contains { Int(flags[$0]) & lostEvents != 0 }
                ? nil : (changes as? [String])?.map(FolderAccess.path)
            MainActor.assumeIsolated { handler.update(affected) }
        }, &context, [root.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               0.2, FSEventStreamCreateFlags(flags)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
        self.handler = handler
        path = FolderAccess.path(root.path)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
