# Clip

A small screen recorder for the macOS menu bar.

- Record an **area**, a **window** (only that window, even if it's covered or moved) or the **whole screen** (the one under the pointer).
- **Pause** and resume; the parts are joined into one video.
- Turn the **pointer** (optionally with **click highlights**), **system sound** and **microphone** on or off. System sound and the microphone are mixed into one audio track.
- Small **MP4** files: HEVC by default (H.264 in Settings). "Compact" records at 30 fps and 1× resolution, "High" at 60 fps and full Retina resolution. A still screen costs almost nothing, because only changed frames are recorded.
- **Trim** right after recording on a strip with frames, with the length and approximate size of the result; tick **No sound** to drop the audio. One Save button, a short note confirms each save with the system trimming bar (the one QuickTime uses). Trimming copies the video without re-encoding, so it's fast and keeps the quality.
- **Shortcuts** work from anywhere and can be changed in Settings: ⌥⇧⌘R starts and stops, ⌥⇧⌘P pauses; separate shortcuts for area, window and whole screen are optional. While recording, the menu bar shows a red timer (grey when paused); click it to stop.
- Recordings go to the Desktop (you can change the folder in Settings). Right-click the menu bar icon for Settings, the recordings folder and Quit.
- Interface in English, Ukrainian and Russian.

## Install

1. Download the zip from [Releases](../../releases), unpack it and move **Clip** to Applications.
2. First launch: right-click → **Open** (the app isn't notarized).
3. Allow Clip in **System Settings → Privacy & Security → Screen & System Audio Recording**, then restart Clip. For the microphone, macOS asks the first time you record with it.

Each new version is signed anew, so after an update macOS may ask for screen recording access again. If Clip is already in the list but recording doesn't work, remove it with "–" and add it again.

Requires macOS 15 or later.

## Build

```sh
swift test
tools/bundle.sh        # dist/Clip.app and a zip
```

`tools/strings.py` generates the localized strings, `tools/make_icon.py` draws the icon (needs Pillow).
