<p align="center"><img src="docs/icon.png" width="128" alt="Downloader icon"></p>

<h1 align="center">Downloader</h1>

<p align="center">A small, quiet Mac app for saving video and audio from the web as MP4 or MP3.<br>
YouTube (including whole channels and playlists), SoundCloud, Mixcloud and <a href="https://github.com/yt-dlp/yt-dlp/blob/master/supportedsites.md">over a thousand other sites</a>.</p>

<p align="center"><a href="https://github.com/mattes-flowspace/downloader-mac/releases/latest"><b>Download the latest release</b></a></p>

<p align="center"><img src="docs/screenshot.jpg" width="640" alt="Downloader window with a queue"></p>

## Features

- **Queue** — paste links one after another; they download in order. Each item keeps its own settings.
- **MP4 or MP3** — best quality by default; MP3s get tags and cover art.
- **Channels & playlists** — paste a channel (`youtube.com/@name`), playlist or SoundCloud set. Everything lands in its own folder, and adding it again later only fetches what's new.
- **Several resolutions at once** — pick 1080p, 720p and 480p and get three files, named `Title [720p].mp4`.
- **Compression** — re-encode to High / Balanced / Small, in H.264 or H.265 (`Title [720p-balanced].mp4`). Works on local video files too: drag them onto the window.
- **Updates** — the app checks GitHub for new versions of itself and of yt-dlp, and installs them with one click.

## Install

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

- **The app** checks the latest GitHub release on launch (and at most every 6 hours while open). When there's a newer version, a bar appears with **Update & Relaunch**. You can also use *Downloader → Check for Updates…*.
- **yt-dlp** — video sites change often, and an outdated yt-dlp is the most common reason downloads fail. The app compares your yt-dlp with the newest one and offers **Update yt-dlp** (runs `brew upgrade yt-dlp ffmpeg`).

## Build from source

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

### Making a release

```bash
zsh release.sh 1.1.0 "What changed"
```

This builds the app, uploads `Downloader.zip` to a new GitHub release, and every installed copy will offer the update.

## Please download responsibly

Downloader is a front end for [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org). Only download content you have the right to download, and respect the terms of the sites you use and the rights of creators.

## License

[MIT](LICENSE)
