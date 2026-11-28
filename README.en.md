# Shiguang Recovery · 拾光恢復

[繁體中文](README.md) · [Downloads](https://github.com/hanktsui96/shiguang-recovery/releases)

An open-source, local photo and video recovery app for macOS. Its icon-first interface draws on Guangdong family homes around the millennium and Windows XP. Explanations live in hover help.

Apple Silicon, macOS 14+. Existing-file comparison needs `/usr/bin/python3` from Apple Command Line Tools. Releases are ad-hoc signed, not Apple-notarized. Build with `./build.sh`; run synthetic checks with `./Scripts/check.sh`.

Choose a source and a destination on another physical drive. The source is opened read only. Pause and wait for the paused state before disconnecting it. Resume is explicit, never automatic. PhotoRec carving can mix existing and deleted files and usually cannot restore original names or directories.

After pausing, compare the source's current media inventory. **Hide existing** first checks complete-file SHA-256, then checks complete recovered content against a corresponding data range within an existing file. The latter applies to read-only, unencrypted APFS on a single physical store; physical overlap, size and samples only identify candidates and never confirm a match. Pending and unreadable items remain visible. “No match” is not proof of deletion. Filtering does not delete recovered output. Encrypted sources and APFS containers spanning physical drives are not supported.

Year filters and oldest-first sorting use dates recorded inside images, not deletion dates; camera clocks may be wrong. Unknown dates are retained by default.

30 language choices include Traditional Chinese, Traditional Cantonese Chinese, Simplified Chinese, Simplified Cantonese Chinese, Japanese, English, French, Thai and Hindi. Seven base languages include interface/help translations; two simplified choices use script conversion. New 1.1.1 prompts are mainly available in Traditional Chinese, Cantonese, English and Japanese; missing text falls back to English. Additional packs cover core labels with English help fallback and need community review. Four optional “Mars text” styles decorate titles/navigation while critical controls remain readable. Tibetan is a future community-review candidate.

<details><summary><strong>Verify it yourself</strong></summary>

Read [permissions and data flow](SECURITY.md), [actual checks and limits](CHECKS.md), and the [AI review prompt](AUDIT_PROMPT.md). Pin a complete commit SHA. The website copies a prompt; it does not submit code or private media to an AI service. Reviewing source does not independently prove that a released binary matches it. Checksums and ad-hoc signatures do not certify absence of malware. No independent security audit or universal legal-compliance certification is claimed.

</details>

The static website is in `website/dist/`. Its interactive demo uses AI-generated imagery, not user-recovered photos, and does not scan raw disks. Build/test output and recovery jobs are excluded from source control.

GPL-2.0-or-later; [PhotoRec attribution and patch notes](THIRD_PARTY.md). Contributions and native-language review are welcome: [CONTRIBUTING.md](CONTRIBUTING.md).
