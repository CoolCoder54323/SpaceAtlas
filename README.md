# Space Atlas

Space Atlas is a native macOS disk usage explorer. Scan a folder or mounted volume, drill into a treemap, and follow the size of a folder over time. Preview a file before deciding whether to collect it for removal. Scans and history stay on your Mac.

![A sample folder in Space Atlas, with a treemap and a list of storage totals](docs/treemap.jpg)

## Build and run

Use macOS 14 or later and Xcode 16 or newer with a Swift 6 toolchain. Swift Package Manager builds the app using Apple frameworks. The repository includes the artwork, sound effects and compiled dial shader.

```sh
swift run SpaceAtlas --scan "$PWD/Sources"
```

This opens the source folder directly. To try the guided tour, run `swift run SpaceAtlas --onboarding`. The practice step creates two temporary text files in a separate collection so you can try the cleanup flow.

To test and build an app bundle for your Mac, run the following from the repository root.

```sh
swift test --no-parallel
./scripts/package.sh
open "dist/Space Atlas.app"
```

The script creates an ad hoc signed app and a ZIP in `dist/`. The build targets your Mac’s architecture. It does not include Apple notarization.

## Explore a scan

- Use **New Scan** to choose a folder, app or volume. **Full Disk Access** is optional. If a path is inaccessible, the scan reports skipped items.
- Compare **On disk** with **File size** to see allocated storage and logical bytes. Switch to **Sunburst** on a mounted volume to inspect nested directories.
- Hover over a folder to peek inside. Click once to pin its preview, then click again to open it. Use **⌘↑** to return to the parent and **⌘R** to rescan.
- Open **Trends** to search for a folder and view its history. A timeline shows its measured size over time and leaves gaps for incomplete scans.
- Add items to **Collection** for review. You can put them back before choosing **Move to Trash** and confirming. Trashed files still occupy space until you empty the Trash.

## Measurement and privacy

The scanner measures directory entries on one filesystem at a time. It counts hard links once within a scan and treats symbolic links as entries. Shared APFS blocks and snapshots can make the space recovered by removing files differ from their measured sizes.

The app keeps folder paths, size readings and scan metadata in the local cache under `~/Library/Caches/io.github.coolcoder54323.spaceatlas/`. Saved folder permissions and settings are local. File previews use macOS services. Opening content stored in a cloud-backed folder can trigger a download through the storage provider.

## Project

- [Contributing and running tests](CONTRIBUTING.md)
- [Reporting a privacy or security concern](SECURITY.md)
- [MIT license](LICENSE)

The [scanner and layout algorithms](Sources/AtlasCore) are independent of the [SwiftUI and AppKit interface](Sources/SpaceAtlas). The scene backgrounds are AI-generated artwork made for Space Atlas. The [sound generator](scripts/generate-sounds.py) synthesizes the bundled cues from scratch.
