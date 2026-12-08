<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
  <img alt="Tagwell: edit MP3 tags, touch nothing else" src="assets/banner-light.svg" width="100%">
</picture>

<br>

<a href="https://github.com/SherinBloemendaal/tagwell/actions/workflows/ci.yml"><img src="https://github.com/SherinBloemendaal/tagwell/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="https://github.com/SherinBloemendaal/tagwell/releases/latest"><img src="https://img.shields.io/github/v/release/SherinBloemendaal/tagwell?style=flat-square&color=7C3AED" alt="Latest release"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-yellow.svg?style=flat-square" alt="License: MIT"></a>
<img src="https://img.shields.io/badge/swift-6.2%2B-F05138.svg?style=flat-square" alt="Swift 6.2+">
<img src="https://img.shields.io/badge/platform-macOS%2015%2B-555555.svg?style=flat-square" alt="macOS 15+">

**Tagwell** is a small, native macOS app for editing MP3 tags: one file at a time, or hundreds at once.<br>
Repo: [github.com/SherinBloemendaal/tagwell](https://github.com/SherinBloemendaal/tagwell)

[Install](#-install) · [Highlights](#-highlights) · [How it works](#-how-it-works) · [Organising a big library](#-organising-a-big-library) · [AI tools (MCP)](#-ai-tools-mcp) · [Shortcuts](#%EF%B8%8F-shortcuts) · [Roadmap](#%EF%B8%8F-roadmap) · [Building](#-building)

</div>

<br>

## ✨ Highlights

- **Only what you changed is written.** Every other part of the tag stays exactly as it was, including data Tagwell does not show: MusicBrainz IDs, iTunes data, lyrics, ratings.
- **The audio is never touched**, and the tag keeps its version (ID3v2.3 stays v2.3, ID3v2.4 stays v2.4).
- **Bulk edit.** Select several files and set artist, album, genre, year or cover art on all of them. Fields that differ show *Mixed*. Number tracks or turn file names into titles in one click.
- **Artist folders.** Every artist gets a folder in the sidebar. Drag files onto a folder to set their artist; drop them on *No Artist* to clear it.
- **Remembers your artists.** Saved artists come back as suggestions in the Artist field, so *Armin van Buuren* is spelled the same way on every file.
- **Search** by title, artist, album or file name.
- **YouTube thumbnails as cover art.** Tagwell searches YouTube for the track's artist and title and shows the thumbnails to pick from, ten at a time with *Load More*. Or paste a link, or let Tagwell find the video in the file name (`Title [ID].mp3`, as yt-dlp names downloads) or in a link in the comment. Thumbnails are cropped to a square by default; in bulk, every file gets its own video's thumbnail.
- **Rename files when saving**, optionally: to `Artist - Title`, or to a name you type. Characters macOS does not allow are replaced, and an existing file is never overwritten.
- **Safe saves.** The new file is written next to the old one and swapped in. Damaged tags and the old ID3v2.2 format are refused, not overwritten.
- **Works with Claude Code.** An optional local MCP server lets AI tools on your Mac read the open files and, when you allow it, tag and save them; every change shows in the window first. See [Local MCP server](docs/mcp.md).

## 📦 Install

```bash
curl -fsSL https://sherin.dev/tagwell/install.sh | bash
```

Pin a release with `bash -s`:

```bash
curl -fsSL https://sherin.dev/tagwell/install.sh | bash -s v1.0.0
```

Searching YouTube for cover art uses [yt-dlp](https://github.com/yt-dlp/yt-dlp), so no API key is needed. Install it once if you want that:

```bash
brew install yt-dlp
```

The script downloads `Tagwell.zip` from the GitHub release, checks it against `SHA256SUMS`, and installs `Tagwell.app` into `/Applications` (or `~/Applications` when `/Applications` is not writable; override with `TAGWELL_INSTALL`). Run it again to upgrade in place. To uninstall, move `Tagwell.app` to the Trash.

### Updates

From 1.3.0 on, Tagwell looks for a new release once a day and offers to install it, with **Tagwell → Check for Updates…** to look right away. Updates come through [Sparkle](https://sparkle-project.org): each one is signed, and Tagwell installs only updates signed with the release key. Versions before 1.3.0 update with the install script or a new download, once.

### Download

[Download Tagwell for Mac](https://sherin.dev/tagwell/download/mac) (`Tagwell-<version>.dmg`), open it, and drag Tagwell onto the Applications folder. It runs on Apple Silicon and Intel Macs with macOS 15 or later.

<details>
<summary><b>Other downloads and the first launch</b></summary>

<br>

Every [release](https://github.com/SherinBloemendaal/tagwell/releases/latest) also has `Tagwell.zip` (the app on its own) and `SHA256SUMS`, which covers both downloads.

> [!NOTE]
> Since version 1.5.1 Tagwell is signed with a Developer ID and notarized by Apple, so it opens without a warning. An older version is blocked the first time when it was downloaded with a browser: open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

</details>

## 🧭 How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
  <img alt="What a save touches: changed fields are rewritten, the rest of the tag is kept byte for byte, the audio is never touched, and an ID3v1 tag is kept in sync" src="assets/how-it-works-light.svg" width="100%">
</picture>

When you save, Tagwell reads the file again, replaces only the frames of the fields you changed, and copies everything else as it was. An old ID3v1 tag at the end of the file is updated as well, so the two never disagree.

Invalid input is caught before anything is written: a full date in an ID3v2.3 file (which only stores a year), or a track number that is not a number.

## 🎧 Organising a big library

Tagwell works well for a large collection of live sets, mixes or recordings that you want to tidy up before importing them into Spotify, Apple Music or a DJ app. Those apps mostly show **title**, **artist**, **album**, **track number** and **cover art**, so those are the fields to get right.

1. **Open the whole folder** with ⌘O or by dropping it on the window. All MP3 files inside, including subfolders, are added and selected.
2. **Sort by artist.** Select the sets of one artist and drag them onto their folder in the sidebar. Use **Add Artist** to create a folder first. *No Artist* shows what is left.
3. **Fill in the rest together.** Select the sets of one event and type the album once, for example `Tomorrowland 2024`, and drop the event's artwork on the cover box.
4. **Cover art from YouTube.** Downloaded the sets from YouTube? *YouTube Thumbnails* gives every selected file its own video's thumbnail, using the video ID in the file name or comment.
5. **Number and name.** *Number Tracks* gives them `1/12`, `2/12`… in list order; *Use File Names* copies the file names into the titles. Turn on *Rename the files to Artist - Title* to tidy the file names as well.
6. **Save All** with ⌥⌘S.

> [!TIP]
> Pick one pattern and stick to it, for example *Artist* = the DJ, *Album* = `Event Year`, *Title* = `Live at Event Year (Stage)`. Streaming apps group by album and artist, so a steady pattern keeps every set of one event together.

> [!NOTE]
> **Spotify local files.** Spotify keeps its own list of the local files it has seen. After you change the tags of a file Spotify already knows, it can show the track twice (the old tags and the new ones), or not show it at all. To fix that, open Spotify's **Settings**, find your folder under **Show songs from** (*Nummers weergeven uit*), and switch it off and on again; Spotify then reads the folder again. Playlists find a local track by its tags, so a playlist that held the track before the change shows it as unavailable: remove that entry and add the track from **Local Files** again.

## 🤖 AI tools (MCP)

Tagwell can serve the [Model Context Protocol](https://modelcontextprotocol.io) on your own Mac, so Claude Code and other MCP clients can work on the files open in Tagwell: read tags and cover art, fill in artists and albums, number tracks, find YouTube thumbnails and save. Turn it on in **Tagwell → Settings… (⌘,)**; it is off by default, and opening other files or changing tags needs **Allow changes** as well.

```bash
claude mcp add --scope user tagwell -- /Applications/Tagwell.app/Contents/MacOS/Tagwell mcp
```

Every change shows in the window as an unsaved edit you can revert, and only a save writes files, the same safe save as ⌘S. The server listens on 127.0.0.1 only, needs a token only you can read, and refuses web pages. [docs/mcp.md](docs/mcp.md) has the tools, the HTTP setup and the safety details.

## ⌨️ Shortcuts

| Action                         | Shortcut |
| ------------------------------ | -------- |
| Open files or folders          | ⌘O       |
| Save the selected files        | ⌘S       |
| Save all edited files          | ⌥⌘S      |
| Select all files in the list   | ⌘A       |
| Search the list                | ⌘F       |
| Show the selected files in Finder | ⇧⌘R   |
| Show all files                 | ⌘1       |
| Show files without an artist   | ⌘2       |
| Add an artist folder           | ⇧⌘N      |
| Settings (local MCP server)    | ⌘,       |

Everything is also in the menu bar: **File** opens, saves and removes files, **Tags** holds the tools for the selected files (number tracks, file names as titles, YouTube thumbnails, cover art, renaming), **Artists** adds, remembers and forgets artist folders, and **Help** opens this page, the release notes and the issue form.

Every toolbar button has a tooltip; hover over it to see what it does. An orange dot in the list marks files with unsaved changes, and Tagwell asks before quitting if there are any.

## 🗺️ Roadmap

Ideas for later. Nothing here is promised.

- **Download from YouTube with [yt-dlp](https://github.com/yt-dlp/yt-dlp).** Paste a link, and Tagwell downloads the audio as MP3 through yt-dlp, fills in the title, artist and cover art from the video, and adds it to the list. yt-dlp would be an optional install, used only when present.

## 🔨 Building

Requires macOS 15 or later and Xcode 26 (Swift 6.2 or later). The one dependency is [Sparkle](https://github.com/sparkle-project/Sparkle), for in-app updates; SwiftPM fetches it and `build-app.sh` puts it in the app.

```bash
./build-app.sh          # build/Tagwell.app for this Mac
UNIVERSAL=1 ./build-app.sh   # Apple Silicon and Intel in one app
scripts/make-dmg.sh     # build/Tagwell-<version>.dmg from build/Tagwell.app
swift test              # run the tests
```

Releases are built by GitHub Actions: push a tag like `v1.2.0` and the [Release workflow](.github/workflows/release.yml) tests, builds a universal `Tagwell.app`, and publishes `Tagwell-<version>.dmg` and `Tagwell.zip` with `SHA256SUMS`, plus `appcast.xml`: the update feed the app reads, signed by `scripts/make-appcast.sh` with the `SPARKLE_PRIVATE_KEY` secret. The key itself lives only in 1Password ("Sparkle update signing key (Tagwell)"); the secret is a copy of it, and the script reads 1Password when run locally. Without that key no further update can be published.

<details>
<summary><b>Project layout</b></summary>

<br>

| Path                   | What it holds                                                              |
| ---------------------- | -------------------------------------------------------------------------- |
| `Sources/ID3Kit`       | Reading and writing ID3v2.3, ID3v2.4 and ID3v1 tags. No AppKit.            |
| `Sources/Tagwell`      | The SwiftUI app: artist folders, file list, single and bulk editors.       |
| `Sources/Tagwell/MCP`  | The local MCP server, its tools and the `Tagwell mcp` stdio bridge.        |
| `Tests/ID3KitTests`    | Tests for the tag code: round trips, kept frames, encodings, validation.   |
| `Tests/TagwellTests`   | Tests for the app: folders, search, artist memory, bulk tools, renaming, YouTube links, the MCP server. |
| `docs/mcp.md`          | How to turn on and connect the local MCP server, its tools and safety.     |
| `install.sh`           | The install script.                                                        |
| `art/`                 | The app icon and the DMG background, as SVG.                               |
| `scripts/make-art.sh`  | Turns `art/` into `Resources/AppIcon.icns` and the DMG background.         |
| `scripts/make-dmg.sh`  | Builds `Tagwell-<version>.dmg` with [dmgbuild](https://github.com/dmgbuild/dmgbuild). |
| `scripts/make-appcast.sh` | Signs `Tagwell.zip` and writes the signed Sparkle feed `appcast.xml`.   |

</details>

## 📄 License

MIT. See [LICENSE](LICENSE).
