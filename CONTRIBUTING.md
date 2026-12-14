# Contributing to Space Atlas

Start with a small folder of disposable files. Check the [build instructions](README.md#build-and-run), then run `swift test --no-parallel` in a signed-in macOS desktop session. Several tests host AppKit windows and simulate clicks. Trash tests create and remove their own fixtures.

## Report a bug

Include the macOS version, chip, filesystem type, reproduction steps, expected behavior and actual result. If totals differ, say which size metric you chose and whether the scan skipped anything. Replace personal paths and screenshots with a small synthetic example. See [SECURITY.md](SECURITY.md) for private reports.

## Make a change

1. Add a focused test under `Tests/AtlasCoreTests` for scanner, history or layout changes, or `Tests/SpaceAtlasTests` for app behavior.
2. Keep fixture files inside a unique temporary directory. Leave the user's real folders, Trash and permissions alone.
3. Run the full suite serially. For a visual change, check small and large windows, keyboard navigation and Reduce Motion. Include a screenshot using made-up filenames.
4. Explain the user-visible change and how you verified it in the pull request. Leave build output, logs, personal configuration and signing material out of the commit.

## Rebuild resources

Normal builds use the checked-in files. If you edit the sound generator, run `python3 scripts/generate-sounds.py`. After changing the Metal shader, regenerate the matching library using Xcode’s Metal toolchain.

```sh
xcrun -sdk macosx metal -target air64-apple-macos14.0 -std=metal3.1 \
  Shaders/DialTransition.metal -o Sources/SpaceAtlas/Resources/DialTransition.metallib
```

To capture the map using synthetic data, run the following in a desktop session.

```sh
mkdir -p .build/screens
SPACE_ATLAS_RENDER_DIR="$PWD/.build/screens" swift test --no-parallel --filter renderAtlasMap
```
