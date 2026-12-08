# AudioRate: app-to-dashboard connection guide

## What is ready

Schema-2 mapping has been reconciled with the current capture implementation.
Native mono PCM16 accepts 16 or 48 kHz. Real-device acceptance remains pending
as recorded in `MERGE_NOTES.md`.

The v0.6 dashboard can watch a **folder on the computer running the browser**,
automatically open the newest completed recording, and generate interval plots
and measurements. Original audio files are read, never overwritten. Audio stays
in the local browser; “import” does not mean an internet upload.

The remaining app task is saving/exporting the recording on iPhone and delivering
the completed session into that computer folder. The HTML cannot access an
iPhone's private app storage or monitor its Files app remotely. This package
does not implement that phone-to-computer transfer. The team's app integration
must supply it, using the storage and consent rules in the capture scaffold.

Forward `AudioRate-demo.html` for the standalone interface, and the full
`AudioRate-analysis-ui.zip` for editable source, this guide and helpers.

## Try folder auto-import now

1. Unzip the source package. In Terminal, enter its `AudioRate-analysis-ui`
   directory and run `python3 start_dashboard.py` (Python 3.9+). On Windows,
   `py start_dashboard.py` is an alternative when Python is installed.
2. Open `http://127.0.0.1:8765` in desktop Chrome or Edge. Keep Terminal open.
   The launcher serves only the HTML on this computer, with no upload endpoint
   and no recording-folder listing. Opening the HTML directly may also work;
   use the launcher if folder access or Web Crypto is unavailable.
3. Create a dedicated folder, for example `AudioRate-Inbox`, on your computer
   or approved encrypted storage. Select **Stable audio files · quick test**,
   click **Choose auto-import folder**, and grant the browser read access.
4. Copy a **finished** WAV, M4A or session ZIP into that folder. Keep the tab
   visible. After two unchanged scans, the recording should appear in the
   overview, interval plots and measurement table. M4A decoding still depends
   on the browser/OS codec support.
5. Look for **Imported**, the recording filename, and **Last import**. Click
   **Stop watching** when you want to review/export without a new session
   replacing the current view.

The scanner runs roughly every 3 seconds, and waits at least 3 seconds after
first observing an unchanged candidate. Allow about 3–6 seconds after files
settle, plus time for hashing, decoding and plots. This is not a real-time stream.
Browser throttling, larger recordings and other analysis can add delay. The tab
must remain open and visible. Reconnect the folder after a page reload.

Quick-test mode uses file size and modification time. A pause in writing can
look like a finished file, so this mode is only for files already closed.
Use the completion-marker contract below for app integration.

## Completion-marker contract

Use one unique directory for each finished session. For example:

```text
AudioRate-Inbox/
  P07_2026-09-23_001/
    audio_A.wav
    metadata.json
    events.csv
    checksums.sha256
    ready.json
```

`recording.m4a` can replace the WAV. Existing scaffold metadata and event files
keep their original formats. `ready.json` is an **additional handoff manifest**.
Metadata, event and checksum files are optional for audio-only testing; include
every payload needed to interpret the session in the manifest.

The app/transfer component should:

1. Finish recording and close all payload files before marking them complete.
2. Preserve the original bytes and compute each file's SHA-256 and byte count.
3. Deliver payloads into a new session directory in the computer's inbox.
   Use temporary names ending in `.part` while transferring. Rename them to
   their final names after writing finishes.
4. Write `ready.json` **last**, preferably by writing a temporary file in the
   same directory and atomically renaming it. Do this at the destination after
   payload delivery is complete. Never keep adding audio to a published session.
5. Keep completed sessions immutable; use a new session ID for each recording.

Select **Completed sessions · ready.json** in the dashboard before choosing the
inbox. The dashboard waits for all declared files and sizes, checks stability,
then verifies every declared SHA-256 before decoding the declared `audio_file`.
If verification fails, the previous analysis remains open and the arrival shows
**Failed**. Fix the transfer, then click **Scan / retry**. Hashes establish byte
integrity against the manifest, not capture quality, authenticity or valid consent.

### Manifest fields

| Field | Requirement |
| --- | --- |
| `schema_version` | Exactly `"audiorate-handoff-1"` |
| `complete` | Boolean `true` |
| `session_id` | De-identified code, 1–100 letters, digits, `_`, `-` or `.` |
| `audio_file` | Relative path of the WAV or M4A to open first; also listed in `files` |
| `files` | Array of 1–63 payload entries, excluding `ready.json` itself |
| `files[].path` | Unique relative path from the marker's directory; use `/`; no absolute paths or `..` |
| `files[].size_bytes` | Exact nonnegative integer byte count |
| `files[].sha256` | SHA-256 of the exact file bytes, as 64 hexadecimal characters |
| `completed_utc` | Optional informational timestamp; not used to align audio or select the latest arrival |

This is an **illustration only**. Replace the byte count and hash with real
values. The placeholder hash below intentionally cannot be imported:

```json
{
  "schema_version": "audiorate-handoff-1",
  "complete": true,
  "session_id": "P07_2026-09-23_001",
  "audio_file": "audio_A.wav",
  "files": [
    {
      "path": "audio_A.wav",
      "size_bytes": 320044,
      "sha256": "REPLACE_WITH_THE_ACTUAL_64_HEX_CHARACTER_SHA256"
    }
  ]
}
```

Supported payloads are WAV, M4A, CSV, JSON and `checksums.sha256`. Keep audio and
its metadata/events in the same directory. The entire import, including the
marker, must fit within 8 GiB and 64 files. Native RIFF WAVs use bounded reads
(up to the RIFF container limit and about six hours of 100 ms summaries). Large
ZIPs must be extracted before import; ZIP compatibility remains limited to
128 MiB. M4A preview is limited to 16 MiB and 24 million decoded frames.
Scanning covers up to three directory levels below the
selected inbox and stops at 2,000 entries; use a dedicated inbox and archive old
sessions elsewhere. Hidden entries, unfinished `.part` files, and exported
`*_analysis` directories / `*_analysis.zip` files are ignored.

At connection time, the newest existing candidate is selected by its files'
modification times, then path for ties. Afterward, newly observed or changed
candidates receive arrival order. If several become ready together, only the
newest ready candidate loads. Older arrivals stay available for manual review;
the dashboard does not cycle backward or batch-export every session. Reconnecting
resets this in-memory arrival history. No complete archive/index is maintained.

### Generate a valid marker for a desktop test

The included helper reads an already-finished session, calculates real byte
counts/hashes, and writes only `ready.json`. It does not record, copy, or alter
the audio. Run from the unzipped source directory:

```sh
python3 tools/mark_ready.py "/absolute/path/AudioRate-Inbox/P07_2026-09-23_001" --audio audio_A.wav
```

For M4A, use `--audio recording.m4a`. The session directory name becomes the
session code unless `--session-id` is supplied. This helper refuses to replace an
existing marker. Only run it after recording and transfer have stopped. It is a
test utility; the production app/transfer component should implement the same
completion contract after finalizing a session.

## Native clock fields

Events use `host_time_ns,label`; metadata supplies `audio_anchor.host_time_ns`
and `audio_anchor.sample_rate`, which must match the WAV header. WAV sample zero
is the anchor. Compute `(event_ns - anchor_ns) / 1e9` with integer subtraction.
The engine's `audio_anchor.sample_time` is never subtracted from file indices.
Missing anchors and unsupported event columns fail import instead of silently
producing unmapped events. `metadata.audio.file` associates the audio file.
Exports use `metadata.bundle_id_local` as `session_id` (null/blank without it).

## Direct connection from a web host

A host page or future native/web bridge can also pass completed file **bytes**
into the same importer. The public JavaScript interface becomes available once
the dashboard script has loaded:

```js
const result = await window.AudioRateDashboard.importFiles(files, {
  preferredAudioPath: "P07_2026-09-23_001/audio_A.wav"
});
if (!result.ok) {
  console.error(result.reason, result.error);
}

window.addEventListener("audiorate:imported", event => {
  console.log(event.detail.path, event.detail.source_sha256);
});

window.AudioRateDashboard.stopWatching();
const status = window.AudioRateDashboard.getStatus();
// { busy: false, watching: false, loaded_file: "..." or null }
```

`files` is an iterable of browser `File` objects or equivalent objects with
`name`, `size`, optional `lastModified`, optional `webkitRelativePath`, and
`arrayBuffer()` returning a Promise of the file bytes. For large files, also
provide `slice(start, end)` returning a Blob-like object whose `arrayBuffer()`
returns exactly that byte range. The native WAV path uses these bounded reads;
an arrayBuffer-only adapter is accepted only up to 16 MiB. Browser File objects
already provide both methods. The preferred path must
exactly match `webkitRelativePath`, or `name` when there is no relative path.
Omit it to select the first audio file. A ZIP import must be the only selected
file; its preferred path, if supplied, refers to the path inside the ZIP.

This API accepts no bare filesystem paths or iPhone URLs. A native bridge must
deliver authorized, completed bytes and any metadata together; bridge code is
the app team's task. Calling `importFiles` stops folder watching. Calls made
while an import/export is busy return `{ok:false, reason:"busy"}` so the host can
wait and retry. Invalid imports return `reason:"import_error"` and an error.
Successful calls return `ok`, `path`, `source_sha256`, `sample_rate_hz`, `channels`
and `duration_s`; they also dispatch `audiorate:imported` on the same window.

Direct API imports do not enforce a `ready.json` manifest automatically; the
host is responsible for completion. Any supplied `checksums.sha256` entries are
checked through the normal importer. Use completed-session folder mode when
you need the manifest size/hash gate. No HTTP upload, unrestricted `postMessage`
handler, background service, or remote file access is exposed. The standalone
page's CSP blocks network connections. The localhost launcher serves the UI
only; it is not the iPhone transfer server.

## Team handoff and validation

- Keep identity separately from de-identified session codes, retain originals,
  and use the project's approved device/encrypted storage. Do not commit
  participant recordings to GitHub. The HTML does not encrypt files or enforce
  consent. The app retains responsibility for capture/storage requirements.
- Connect the native save/export and computer-side delivery, then test one
  short non-participant recording from the actual iPhone setup. Check the file
  inventory, duration, rate, filename and source hash against the saved files.
- Interrupt a test transfer before publishing the marker: no session should
  load. Publish the valid marker: one import should occur. Leave the folder
  unchanged: it should not re-import. Stop watching during review and confirm
  the current analysis stays open.
- If required, test the chosen wired/wireless microphones separately. Folder
  intake does not establish which microphone iOS actually used or whether its
  processing preserved breathing signals.

Automated checks exercise manifest verification, file stability, newest-arrival
selection, deduplication, retry, cancellation, permission loss, the host API and
the marker helper. UI checks use DOM/canvas doubles. Live browser folder
permission, actual M4A decoding, background behavior and the iPhone-to-computer
connection still require testing on your team's hardware.

## Browser references

- [Chrome: File System Access API](https://developer.chrome.com/docs/capabilities/web-apis/file-system-access)
- [MDN: showDirectoryPicker](https://developer.mozilla.org/en-US/docs/Web/API/Window/showDirectoryPicker)

Folder access requires a supporting browser, a secure context and an explicit
user selection. Localhost is the supplied development setup. Manual file/ZIP
import remains available when directory handles are unavailable.
