# AudioRate — post-capture audio analysis · v0.6.0

Reconciled against the repository's schema-2 capture implementation and
`../docs/reviews/2026-09-24-audio-analysis-dashboard.md`. Real-device bundle
acceptance remains pending; see `MERGE_NOTES.md` for evidence and limits.

- WAV analysis reads bounded chunks and retains 100 ms summaries and exact interval statistics.
- Native mono PCM16 at 16 or 48 kHz is accepted; the WAV rate is checked against metadata readbacks.
- Events use `host_time_ns,label` and `audio_anchor`; integer nanoseconds are preserved.
- Session IDs in analysis JSON and interval/event CSV exports come from `bundle_id_local`.
- Unpacked sessions support up to 8 GiB total. Large ZIPs must be extracted first.

## Start

Open `AudioRate-demo.html` in desktop Chrome/Edge, or run the included local
launcher from the unzipped source directory:

```sh
python3 start_dashboard.py
```

Open `http://127.0.0.1:8765`. The launcher serves only the HTML on this computer;
there is no upload endpoint or recording-folder listing. Python 3.9+ is required
for the helpers. The HTML includes all its JavaScript; no CDN is used.

Use **Open session folder** for a native recording session or **Open WAV / M4A /
ZIP** for individual files and small archives. For large session ZIPs, extract
on your computer and select the extracted folder. The browser cannot watch an
iPhone's private storage remotely. Phone-to-computer delivery remains the app
team's integration task; see `APP_CONNECTION_GUIDE.md`.

## Folder auto-import

Choose a dedicated computer folder and grant read access. Do not choose macOS
Library / app-internal folders. For Voice Memos tests, export finished recordings
into an ordinary folder first.

- **Completed sessions · ready.json** verifies every declared file size and
  SHA-256 before importing. Publish the completion marker last.
- **Stable audio files · quick test** waits for unchanged size/modification time
  for at least three seconds. Use this only with already-finished files; it is
  not proof that recording stopped. The source of truth is the complete session
  bundle copied from the phone; stability applies to that desktop copy, never a
  live recording directory.

The watcher checks roughly every three seconds while the tab is visible.
Processing long sessions also takes time to read, analyze and hash their bytes.
The newest ready arrival replaces the current view. Stop watching to review or
export undisturbed. Unchanged arrivals do not repeatedly import. Use **Scan /
retry** after fixing a failed transfer. Reloading requires choosing the folder
again. Manual and host-API imports stop watching. No files are written back to
that folder and no network upload takes place.

## Bounded-memory native WAV path

File inputs, selected folders and watched native WAVs retain browser File/Blob
references. Header parsing reads chunk headers and skips unrelated payloads.
The sample pass and incremental SHA-256 each read at most **512 KiB** at a time.
Source bytes and a whole-recording Float64 sample array are never retained by
this path. Every sample contributes to the summary statistics; this is not
sample skipping or audio resampling.

Each 100 ms bin retains min/max, sum, sum of squares, counts, and the signs needed
to combine zero-crossing counts correctly across boundaries. Interval statistics
combine complete bins and reread only partial edge bins. This supports exact
custom bounds without keeping all samples. Results can differ from a one-pass
sum only by floating-point rounding.

The overview and comparison waveforms plot min/max summaries. They are clearly
labeled as summarized views, not individual-sample traces. Normalization applies
a documented peak gain to the display. The original file remains authoritative.

Spectra and spectrograms read short native-rate FFT windows on demand. They do
**not** FFT the 10 Hz amplitude envelope. At most four selected intervals' detail
results are cached; deselecting releases their cached detail. Playback uses the
original file's Blob, without copying it into an application sample buffer.
Browser decoder/playback internals have their own memory behavior.

Limits are explicit:

| Input or output | Limit / handling |
| --- | --- |
| Unpacked session | 8 GiB total, 64 files |
| Native WAV | RIFF's approximately 4 GiB container limit; up to 216,000 summary bins, about six hours |
| WAV encoding | Little-endian RIFF PCM8/16/24/32 or float32/64; 1–8 channels; supported PCM extensible GUIDs |
| ZIP compatibility | 128 MiB compressed and expanded; extract larger archives before import; no ZIP64 |
| M4A compatibility | 16 MiB source and 24 million decoded frames; whole-file browser decoder; use PCM WAV for long sessions |
| Parsed text sidecars | 8 MiB each; events limited to 10,000 rows; larger sensor CSVs remain file references |
| Interval table | 2,000 rows; increase interval duration for long sessions |
| Selected plots | Four intervals; up to 900 waveform columns and 200 spectrogram columns each |
| Sample CSV | One million rows per selected interval; samples read in chunks, output CSV assembled within this limit |
| Original inside analysis ZIP | 16 MiB; larger originals download separately via **Download original file** |

The small ZIP compatibility path retains expanded source bytes. M4A uses browser
whole-file decoding. Neither path is represented as bounded-memory native WAV
processing. RF64, CAF, MP3, encrypted ZIPs and protected/multi-track M4A are not
supported. M4A decoding depends on browser/OS codec support; lossy AAC cannot be
restored to original microphone samples. M4A event timing remains unverified and
is not mapped onto the decoded timeline.

## Events and clock precision

Schema-2 mapping is defined by the capture specs:

- WAV sample zero is `audio_anchor.host_time_ns`. A file index `i` maps to
  `anchor.host_time_ns + i / anchor.sample_rate * 1e9`.
- Events use `time_s = (event.host_time_ns - anchor.host_time_ns) / 1e9`.
  Subtract integer nanoseconds before converting to seconds.
- `audio_anchor.sample_time` is the engine's running position. It is never
  subtracted from WAV indices. Invented seconds/sample-index event schemas are rejected.
- Event import fails when the anchor is missing/invalid, its rate disagrees with
  the WAV, or metadata associates the events with a different audio file.
- Events before sample zero or at/after the exclusive recording end remain
  listed but are not plotted. Original nanoseconds are retained in exports.
- Audio-only analysis remains available without metadata or events.

Mapping does not independently establish physical synchronization.

## Graphs, measurements and exports

The default interval is 10 seconds. Select up to four intervals or add an exact
start/end range. Partial final intervals are retained. Changing interval length
resets custom ranges. Channel switching rereads the selected channel.

Available views: original-amplitude min/max waveform, normalized waveform,
frequency PSD, spectrogram, and 100 ms RMS envelope. Measurements include RMS,
peak, DC, exact-zero percentage, near-full-scale percentage, crest factor and
zero crossings. Spectral metrics include centroid, 95% roll-off and band power.
They are signal measurements, not breathing-rate or HRR estimates.

The default normalization uses one peak gain for the entire recording, preserving
amplitude differences between intervals. Optional per-interval normalization
hides those differences. Neither mode alters raw samples, RMS, spectra, playback
or source bytes. Silent intervals use gain 1.

The analysis ZIP includes `analysis.json` with hashes, native rate, analysis
storage method, clock warnings and intake provenance; interval and spectral
measurement CSVs; per-interval spectra and RMS envelopes; plot PNGs; and mapped
events. Selected raw/normalized sample CSVs are separate downloads. Large source
files are downloaded separately so ZIP export does not rebuffer a full session.

SHA-256 hashes are incremental. The bundled hash.js SHA-256 implementation has
one documented local padding fix for lengths at/above 512 MiB, tested against
Node crypto. Licenses and change notice are in `vendor/SHA256-LICENSES.txt`.
Hashes detect changes relative to supplied manifests, not capture quality.

No audio is uploaded, encrypted by this HTML, or committed to GitHub. Use the
project's consent, identity-separation and approved-storage procedures. Closing
the page discards analysis state; export what you need to keep.

## Numerical methods

PSD: periodic Hann, normally 1,024 samples, up to 64 evenly spaced periodograms;
FFT size decreases for short intervals. Fewer than eight samples are zero-padded
within the interval only. One-sided scaling is FS²/Hz, doubled on interior bins.
Centroid/roll-off are power-weighted; bands are 0–200, 200–1,000, 1,000–4,000 and
4,000–Nyquist Hz. Unavailable bands are blank.

Spectrogram: periodic Hann, normally 512 samples, up to 200 evenly spaced columns,
−100 to −20 dB re FS²/Hz display scale. It can omit brief events between columns.
PSD display range is −150 to 0 dB, RMS display floor −120 dB; these are display
limits. Zero-power dB measurements are null/blank, displayed as −∞.

Near-full-scale means `abs(sample) >= 0.999`, a possible clipping indicator.
Exact zeros do not prove dropouts. Zero crossings ignore zeros and preserve the
last nonzero sign across streaming chunks/bins, resetting at an interval start.

## Edit, rebuild and test

| File | Purpose |
| --- | --- |
| `src/index.html`, `src/styles.css` | Controls, labels and layout |
| `src/app.js` | UI state, asynchronous interval detail, plots and downloads |
| `src/core.js` | Numerical reference helpers, precision-safe JSON and clock adapter |
| `src/wav-stream.js` | Bounded WAV parser, summaries, interval statistics and FFT reads |
| `src/io.js` | Lazy File/Blob references, hashes, session context and compatibility imports |
| `src/watch.js` | Folder polling and completion verification |
| `src/m4a.js` | Container inspection and browser preview decoding |
| `build.py` | Embeds sources and licensed dependencies into the standalone HTML |
| `start_dashboard.py`, `tools/mark_ready.py` | Local launcher and completion-marker helper |

```sh
python3 build.py
node --test tests/*.test.cjs
```

Node 20+ and Python 3.9+; no installation or CDN is required to use the bundled
sources. The long-file regression takes additional time and synthesizes data
in bounded chunks; it writes no participant recording.

Tests cover numerical/reference agreement across PCM and float encodings,
clock precision, schema-2 event validation, native sample rates, long-session bounded
reads/hashing, imports, checksum rejection, exports, watch lifecycle and timer
ownership. UI tests use DOM/canvas doubles. Live browser permission/rendering,
actual M4A decoding and the native phone transfer still need hardware testing.
The real native metadata/header merge gate is skipped until its inputs exist;
do not report it as passed. Instructions are in `MERGE_NOTES.md`.

Sensor CSVs remain file references and count toward the 8 GiB session limit.
They are hashed in bounded chunks when listed in a checksum or ready manifest;
this adds I/O proportional to their size, without decoding or retaining them.

## AirPods and wired breath comparison

Open [Paired breath review](breath-pair.html) directly in a desktop browser with
Web Audio and M4A support. This is a local tool for short paired bench recordings.
It reads the files you select and downloads a JSON report.

1. On the first phone, select AirPods as the recording input in Voice Memos and
   verify the route. On the second, run AudioRate with the wired mic and the
   `TEST` code. Wear both mics as you would for the comparison.
2. Start both recordings, make one distinct clap audible to both mics, and
   record at least 65 seconds of normal nasal breathing after the clap. For a
   post-exercise run, make a separate pair and clap just before the review period.
3. Export the Voice Memo (`.m4a`) and the wired bundle's `audio_A.wav` to a
   local folder outside the repository. Load both files in the review page. If
   the browser cannot decode the memo, convert it to PCM WAV on macOS with
   `afconvert -f WAVE -d LEI16 memo.m4a memo.wav` and load the converted copy.
4. Click the same clap in each waveform and choose **Set clap** for each.
   Use the cursor time field to refine the selection if needed. Click **Align
   recordings**. The default window is 60 seconds starting 2 seconds after
   each clap. Both cursor times now measure seconds from the window start.
5. Listen to each clip separately. For each audible inhale, click its onset
   in the waveform or enter its time, then choose **Mark inhale**. Check
   **Finished reviewing this recording** after each pass, including a pass
   with zero audible inhales. Download the JSON before reloading the page.

The report includes both rates and their signed difference (AirPods minus
wired), the timestamped matches, and the marks unique to each recording.
Each mark can match at most one mark in the other recording. The default
tolerance is ±0.5 seconds. The single clap aligns a constant time offset.
The waveforms display channel 1 of each browser-decoded recording with
independent display gain. Use the waveform for timing and the audio for
identifying inhales.
