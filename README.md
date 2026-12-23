# ⚠️ WARNING ⚠️
---
THIS TOOL IS COMPLETELY VIBECODED AND I HAVE NOT VALIDATED WHAT IT DOES OR IF IT BREAKS SOMETHING.
USE AT YOUR OWN RISK!

---

# DiskMap

A TreeSize/WinDirStat-style disk space viewer for macOS. It shows the whole file system as a
treemap next to a size-sorted folder list. It only reads file names and sizes, and never changes anything.

## Build and run

    ./build.sh --run        # needs Xcode; creates build/DiskMap.app

Drag `build/DiskMap.app` to Applications if you want to keep it there.

For a complete scan, turn on DiskMap in System Settings > Privacy & Security > Full Disk Access,
then reopen it. Some folders belong to macOS itself and stay unreadable even then; the info button
at the bottom right lists them.

## Use

| Action                      | How                                                 |
| --------------------------- | --------------------------------------------------- |
| See what a block is         | Point at it; the path and size appear at the bottom |
| Select                      | Click a block or a row; the other view follows      |
| Zoom in                     | Double-click a folder's title bar or a row, or ⌘↓ |
| Zoom out                    | ⌘↑, or click the path above the map               |
| Find a kind of file         | Click a file type on the right                      |
| Reveal in Finder, copy path | Right-click                                         |

## What the sizes mean

Sizes are space used on disk, in decimal units like Finder. Hard links and exact APFS copies
are counted once. Files that are only in iCloud take no space and are not downloaded. Other disks
and mounted disk images are left out of a scan of the startup disk; scan them separately.

## Code

- `Sources/CBulkScan`: reads directories with `getattrlistbulk`
- `Sources/DiskCore`: scanner, file tree, mount rules, treemap layout and drawing
- `Sources/DiskMap`: the app
- `Sources/scanbench`: `swift run -c release scanbench <folder> [map.png]` times a scan
- `swift test` runs the tests
