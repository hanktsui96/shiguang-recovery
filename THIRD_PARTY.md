# PhotoRec

The recovery engine is PhotoRec 7.2, copyright Christophe Grenier and contributors,
licensed under GNU GPL version 2 or later. Website: https://www.cgsecurity.org/.

The exact upstream source archive and GPL license accompany the application.
`patch_engine.py` contains all local changes: headless progress/result events,
stopping on read errors, idempotent cancellation, and accepting an inherited
read-only descriptor by `dup()` (never reopening the protected device after uid
drop, and rejecting writable descriptors). A legacy direct-launch path can also
drop administrator privileges after opening the source. The file-carving algorithms are unchanged.
Rebuild with `./build.sh`; Apple Command Line Tools and Python 3 are required.

The Swift application and helper are also provided under GPL-2.0-or-later.

## Optional FFmpeg

M2TS/MTS/TS compatibility previews may invoke a separately installed Homebrew FFmpeg executable. FFmpeg is optional and is not distributed in this application or its source archive. Its codecs, build options and licensing depend on the user’s installation. The application passes local media through a pipe to produce a bounded temporary preview.
