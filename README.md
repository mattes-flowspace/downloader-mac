<p align="center"><img src="docs/icon.png" width="128" alt="Downloader icon"></p>

<h1 align="center">Downloader</h1>

<p align="center">A small, quiet app for <b>Mac and Windows</b> to save video and audio from the web as MP4 or MP3.<br>
YouTube (including whole channels and playlists), Instagram videos and Reels, SoundCloud, Mixcloud and <a href="https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md">over a thousand other sites</a>.</p>

<p align="center"><a href="https://github.com/mattes-flowspace/downloader-mac/releases/latest"><b>Download the latest release</b></a></p>

<p align="center"><img src="docs/screenshot.jpg" width="640" alt="Downloader window with a queue"></p>

## Features

- **Queue** — paste links one after another; they download in order. Each item keeps its own settings.
- **MP4 or MP3** — best quality by default; MP3s get tags and cover art.
- **Channels & playlists** — paste a channel (`youtube.com/@name`), playlist or SoundCloud set. Everything lands in its own folder, and adding it again later only fetches what's new.
- **Instagram** — paste the link of a public Reel or post. Posts with several videos save all of them. File names include the post's ID, like `Video by name [Chunk8-jurw] [720x1280].mp4`. Whole profiles, stories and private posts aren't supported.
- **Several resolutions at once** — pick 1080p, 720p and 480p and get three files, named `Title [720p].mp4`.
- **Compression** — re-encode to High / Balanced / Small, in H.264 or H.265 (`Title [720p-balanced].mp4`). Works on local video files too: drag them onto the window.
- **Updates** — the app checks GitHub for new versions of itself and of yt-dlp, and installs them with one click.

## Install on Windows

1. Download `Downloader-Setup-….exe` from the [latest release](https://github.com/mattes-flowspace/downloader-mac/releases/latest) and run it.
2. The installer isn't signed, so Windows SmartScreen may warn: click **More info → Run anyway**.
3. On first launch the app downloads its engine (yt-dlp, FFmpeg and Deno, about 150 MB) into its own folder — nothing else to install.

Windows 10 or 11, 64-bit.

## Install on Mac

1. Install the download engine with [Homebrew](https://brew.sh):
   ```bash
   brew install yt-dlp ffmpeg
   ```
2. Download `Downloader.zip` from the [latest release](https://github.com/mattes-flowspace/downloader-mac/releases/latest), unzip it, and move `Downloader.app` to your Applications folder.
3. The app isn't notarized by Apple, so the first time, **right-click it → Open → Open**. If macOS says it is damaged, run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Downloader.app
   ```

Requires macOS 14 (Sonoma) or later, Apple Silicon or Intel.

## Updates

- **The app** checks the latest GitHub release on launch (and at most every 6 hours while open). When there's a newer version, a bar appears with **Update & Relaunch** (Mac) or **Update & Restart** (Windows). On the Mac you can also use *Downloader → Check for Updates…*.
- **yt-dlp** — video sites change often, and an outdated yt-dlp is the most common reason downloads fail. The app compares your yt-dlp with the newest one and offers **Update yt-dlp** (Mac: `brew upgrade yt-dlp ffmpeg`; Windows: the app's own copy updates itself).

## Build from source

### Mac

Only the Xcode Command Line Tools are needed (`xcode-select --install`).

```bash
git clone https://github.com/mattes-flowspace/downloader-mac.git
cd downloader-mac
zsh build.sh            # builds ~/Applications/Downloader.app
```

| File | What it is |
|---|---|
| `Sources/main.swift` | The app: queue, download/encode pipeline, interface |
| `Sources/Updater.swift` | Update checks for the app and for yt-dlp |
| `Sources/icon.swift` | Draws the app icon |
| `build.sh` | Compiles a universal app bundle |
| `release.sh` | Bumps `VERSION`, tags, and publishes a GitHub release |

### Windows

The Windows app is an [Electron](https://www.electronjs.org) app in [`windows/`](windows) with the same features and design. It runs on a Mac too, for development:

```bash
cd windows
npm install
npm start               # run the app
npm run smoke           # end-to-end test: real downloads + compression
npm run dist            # build the Windows installer into windows/dist
```

| File | What it is |
|---|---|
| `windows/engine.js` | Queue, download/encode pipeline, engine install (plain Node) |
| `windows/main.js` | Window, updates (electron-updater) |
| `windows/renderer/` | Interface (HTML/CSS/JS) |
| `windows/test/smoke.js` | Headless end-to-end test, run by CI on Windows |

GitHub Actions builds and tests the installer on Windows for every change in `windows/` ([workflow](.github/workflows/windows.yml)).

### Making a release

```bash
zsh release.sh 1.1.0 "What changed"
```

This builds the Mac app and uploads `Downloader.zip` to a new GitHub release. GitHub Actions then builds the Windows installer and attaches it to the same release. Installed copies on both systems will offer the update.

## Please download responsibly

Downloader is a front end for [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org). Only download content you have the right to download, and respect the terms of the sites you use and the rights of creators.

## License

[MIT](LICENSE)
