# Synthetic decoder fixtures

These two 250 ms, 1 kHz tones were generated for automated tests. They contain
no participant recordings. `tone-aac.m4a` is AAC at 44,100 Hz and
`tone-alac.m4a` is Apple Lossless at 48,000 Hz. FFprobe independently confirmed
their codecs, rates, and channel counts. The AAC media duration includes encoder
priming and differs from its edited presentation duration; the application does
not assume that MP4 media duration or encoded sample indices equal decoded timing.

The browser decoder is replaced by a test double in Node tests. These fixtures
test actual container parsing and can be used for a manual browser import check;
they do not establish browser codec compatibility or instrument validation.

Generation commands (FFmpeg; no FFmpeg dependency in the HTML):

```sh
ffmpeg -f lavfi -i 'sine=frequency=1000:sample_rate=44100:duration=0.25' -c:a aac -b:a 96k tone-aac.m4a
ffmpeg -f lavfi -i 'sine=frequency=1000:sample_rate=48000:duration=0.25' -c:a alac tone-alac.m4a
```
# Native schema fixture status

`schema-example.metadata.json` is a synthetic regression example made from the
field names in the review. It is **not** a metadata.json exported by the native
app and does not satisfy the real-bundle merge gate. It now follows the repository schema-2 field layout, with a deliberately large
uint64 clock value to test precision; it is still fabricated.
Run `native-bundle.test.cjs` with `AUDIORATE_REAL_METADATA` and
`AUDIORATE_REAL_WAV` pointing at a de-identified native export to exercise that
gate. Do not commit participant recordings or identifying metadata as fixtures.
