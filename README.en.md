# Shiguang Recovery · 拾光恢復

Original pixel CRT, floppy and folder icons, optional static CRT texture, and a quick viewer with zoom and fit-to-window.

Open the searchable offline feature manual from the XP or macOS Help menu; it covers 30 interface languages. Large previews initially use about 90% of available screen width and height and can be resized.

[繁體中文](README.md) · [Downloads](https://github.com/hanktsui96/shiguang-recovery/releases)

An open-source photo and video recovery app for macOS. Data is processed locally.

Apple Silicon, macOS 14+. Existing-file comparison needs `/usr/bin/python3` from Apple Command Line Tools. Releases are ad-hoc signed, not Apple-notarized. Self-builds may set `SHIGUANG_SIGNING_IDENTITY` to an existing signing identity; ad-hoc signing remains the default. Build with `./build.sh`; run synthetic checks with `./Scripts/check.sh`.

The progress bar shows MB/s over roughly the last five seconds. Built-in viewers enlarge photos and play decodable videos; Sony SR2/ARW decoding and date extraction are supported. Format support does not make damaged fragments complete or restore missing data.

MOV and other videos play inside the app, with controls below the picture. Optional local Homebrew FFmpeg provides compatibility decoding when needed. AVI, FLV, MKV, DV and RM were recovered and decoded from a synthetic disk. Larger or difficult videos may show only the first roughly 20 seconds. FFmpeg is not bundled; previews leave originals unchanged and do not restore missing content.

Open multiple independent XP media windows, including the same file more than once, tile them, or bring off-screen windows back. Additional file browsers keep their own filters. Settings control preview size and autoplay on opening (off by default).

Optional visual labels use Ollama on this Mac. Open the preview's Ollama panel and press Analyze to send a photo thumbnail or up to three video frames to a local vision model. Supply Ollama and the model separately. Labels are stored locally per job and are searchable; results may be inaccurate.

Classification, date sorting and search run in the background. Search input is debounced; thumbnails use bounded concurrency and caching.

The grid loads more near the bottom. Previous/next buttons or arrow keys browse the filtered order captured when a file is opened. Stars are stored locally per job and can filter the grid. The information panel separates embedded media dates from file modification time and shows dimensions and duration when readable.

Drag a Files thumbnail, preview photo or preview title filename to Finder or an input that accepts attachments. Click a grid filename or open a preview, press ⌘C, then ⌘V at the destination; the preview toolbar also has a copy button. Transfers use the recovered original, and dragging allows copying only. The destination must support file or image paste.

Opening a recovery job uses the Windows XP-style main window, retaining the top menus, toolbar and Scan / Files / History sidebar. Open a photo or video from Files to browse, star it or view information. The Guangzhou home opening remains on first launch.

Use `open -n "拾光恢復.app" --args --browse-results "/path/to/job"` to open an existing job without automatically starting or resuming a scan. Missing date metadata is read into memory without rewriting the job’s date indexes through this entry point.

Choose one or more sources, each with its own job and controls, and a destination on another physical drive. The source is opened read only. When needed, macOS authorizes the selected device’s read-only open right. The same connected disk can reuse access within one app session; ejecting, disconnecting or quitting releases it. The worker and PhotoRec normally run as the user. Ad-hoc updates may still require reconfiguring Full Disk Access. Pause and wait for the paused state before disconnecting it. Resume is explicit, never automatic. Denied or cancelled resume authorization preserves progress; the permission prompt can open system disk-access settings. PhotoRec carving can mix existing and deleted files and usually cannot restore original names or directories.

After pausing, compare the source's current media inventory. **Hide existing** first checks complete-file SHA-256, then checks complete recovered content against a corresponding data range within an existing file. The latter applies to read-only, unencrypted APFS on a single physical store; physical overlap, size and samples only identify candidates and never confirm a match. Pending and unreadable items remain visible. “No match” is not proof of deletion. Filtering does not delete recovered output. Encrypted sources and APFS containers spanning physical drives are not supported.

Year filters preserve the selected photo/video category. Dates come from embedded media metadata; years prefer valid embedded date strings before UTC normalization. They are not deletion dates; device clocks may be wrong. Missing or invalid dates stay unknown and remain visible by default.

30 language choices and optional Mars display styles. Some help text falls back to English.

The playable opening visits an ordinary Guangzhou home in 2002. It uses a bundled floppy image and PhotoRec to recover a tutorial photo; the people, photos and scenes are fictional artwork. Sources can scan, pause and resume independently. Concurrent scanning and independent pause were verified with two test images; physical devices were checked only for interface switching.

<details><summary><strong>Verify it yourself</strong></summary>

Read [permissions and data flow](SECURITY.md), [actual checks and limits](CHECKS.md), and the [AI review prompt](AUDIT_PROMPT.md). Pin a complete commit SHA. The website copies a prompt; it does not submit code or private media to an AI service. Reviewing source does not independently prove that a released binary matches it. Checksums and ad-hoc signatures do not certify absence of malware. No independent security audit or universal legal-compliance certification is claimed.

</details>

The static website is in `website/dist/`. Its interactive demo uses AI-generated imagery, not user-recovered photos, and does not scan raw disks. Build/test output and recovery jobs are excluded from source control.

GPL-2.0-or-later; [PhotoRec attribution and patch notes](THIRD_PARTY.md). Contributions and native-language review are welcome: [CONTRIBUTING.md](CONTRIBUTING.md).
