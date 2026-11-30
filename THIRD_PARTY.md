# PhotoRec

The recovery engine is PhotoRec 7.2, copyright Christophe Grenier and contributors,
licensed under GNU GPL version 2 or later. Website: https://www.cgsecurity.org/.

The exact upstream source archive and GPL license accompany the application.
`patch_engine.py` and `Scripts/photorec_catalog.inc` contain the local changes: headless progress/result events,
stopping on read errors, idempotent cancellation, candidate-sector indexing and accepting an inherited
read-only descriptor by `dup()` (never reopening the protected device after uid
drop, and rejecting writable descriptors). A legacy direct-launch path can also
drop administrator privileges after opening the source. The file-carving algorithms are unchanged.
Rebuild with `./build.sh`; Apple Command Line Tools and Python 3 are required.

The Swift application and helper are also provided under GPL-2.0-or-later.

## Optional FFmpeg

Compatibility decoding may invoke a separately installed Homebrew FFmpeg executable. FFmpeg is optional and is not distributed in this application or its source archive. Its codecs, build options and licensing depend on the user's installation. The app passes a bounded private input through a read-only descriptor with restricted protocols and demuxers to create temporary playback copies or previews.

## Optional Ollama

Local visual labels use a separately managed Ollama service and vision model on this Mac. Neither Ollama nor model weights are bundled or automatically downloaded.
