# Mac Search

A fast file name search app for macOS, in the style of "Everything" on Windows. Type, and the matches show at once.

**[Website](https://gitsambhal.github.io/mac-search/)** | **[Download](https://github.com/gitSambhal/mac-search/releases/latest)**

![The main window](docs/images/main.png)

## Features

- **Instant results** from its own index of every file name. The index follows changes on the disk.
- **Quick search panel** from the menu bar icon or a keyboard shortcut (`⌃⌥Space`).
- **Location bar** that shows the folder of the selected file. Click a folder to open it.
- **Filters** by type, size, date and folder, as a form or as typed text.
- **Columns** that you can show, hide and sort: name, path, type, size, date modified, date created.
- **Quick Look** preview with the Space key.
- **19 themes**, light and dark.
- **Usage charts** that stay on your Mac.

| Quick search | Usage |
|---|---|
| ![Quick search panel](docs/images/quick.png) | ![Usage charts](docs/images/usage.png) |

## Install

Needs macOS 14 or later, on Apple silicon or Intel.

1. Download `MacSearch.zip` from the [latest release](https://github.com/gitSambhal/mac-search/releases/latest).
2. Open the zip file. Move the app to your Applications folder.
3. Open the app. macOS blocks it, because Apple did not notarize it.
4. Go to System Settings > Privacy & Security. Click **Open Anyway**.
5. Give the app Full Disk Access if you want results from protected folders.

To check the download, compare it with the checksum in the release:

```bash
shasum -a 256 ~/Downloads/MacSearch.zip
```

## Build it yourself

Needs Xcode or the Swift 6 toolchain. The app has no third-party dependencies.

```bash
git clone https://github.com/gitSambhal/mac-search.git
cd mac-search
swift test
scripts/build_app.sh
```

`scripts/package.sh` makes the universal zip file for a release.

macOS removes Full Disk Access when an ad-hoc signed app is rebuilt. To keep it, create a code signing
certificate with the name `Seek Local Signing` in Keychain Access.

## Search syntax

| Type this | To find |
|---|---|
| `two words` | names with both words |
| `"exact phrase"` | the words in this order |
| `-draft` | names without this word |
| `ext:pdf,png` or `*.pdf` | these file types |
| `kind:folder` | folders only |
| `in:~/Documents` | files inside this folder |
| `size:>10mb` | files by size |
| `dm:today`, `dm:last7days` | files by date modified |
| `inv*.pdf` | wildcard match on the whole name |
| `regex:^img_[0-9]+` | regular expression |
| `content:invoice` | text inside files (uses Spotlight) |

## Speed

One test on an Apple M1 Pro with 1.84 million items:

| Step | Time |
|---|---|
| First index | 11.5 s |
| Load the saved index | 28 ms |
| Most searches | 6 to 30 ms |
| Regular expression over all names | about 0.8 s |

Run `SEEK_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter BenchTests` to measure your Mac.

## Privacy

- The app has no network code.
- The index holds the names of your files. It is in `~/Library/Application Support/Seek`, and only your user can read it.
- The usage screen saves counts only. It does not save search text or file names.

## License

[MIT](LICENSE). Copyright 2026 Suhail Akhtar.
