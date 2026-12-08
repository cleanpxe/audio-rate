'use strict';

const get = id => document.getElementById(id);
const tracks = [createTrack('airpods', 'AirPods · Voice Memo'), createTrack('wired', 'Wired · AudioRate WAV')];
let reviewWindow;
let context;
let playback;

function createTrack(key, label) {
  const panel = get('track').content.firstElementChild.cloneNode(true);
  panel.querySelector('h2').textContent = label;
  get('tracks').append(panel);
  const track = {key, marks: [], clap: null, cursorTime: 0};
  for (const name of ['file', 'status', 'cursor', 'play', 'pause', 'clap', 'mark', 'undo', 'marks', 'reviewed']) {
    track[name === 'clap' ? 'setClap' : name === 'marks' ? 'markList' : name] = panel.querySelector('.' + name);
  }
  track.canvas = panel.querySelector('canvas');
  track.file.addEventListener('change', () => load(track));
  track.canvas.addEventListener('click', event => {
    if (!track.audio) return;
    stop();
    const rect = track.canvas.getBoundingClientRect();
    setCursor(track, (event.clientX - rect.left) / rect.width * span(track));
  });
  track.cursor.addEventListener('focus', () => stop());
  track.cursor.addEventListener('change', () => setCursor(track, track.cursor.valueAsNumber));
  track.setClap.addEventListener('click', () => {
    if (!commitCursor(track) || !resetWindow()) return;
    track.clap = track.cursorTime;
    redraw();
  });
  track.play.addEventListener('click', () => play(track));
  track.pause.addEventListener('click', () => stop());
  track.mark.addEventListener('click', () => {
    if (!commitCursor(track)) return;
    if (track.cursorTime >= span(track) || track.marks.includes(track.cursorTime)) return;
    track.marks.push(track.cursorTime);
    track.reviewed.checked = false;
    redraw();
  });
  track.undo.addEventListener('click', () => {
    track.marks.pop();
    track.reviewed.checked = false;
    redraw();
  });
  track.reviewed.addEventListener('change', report);
  return track;
}

async function load(track) {
  const file = track.file.files[0];
  track.file.value = '';
  if (!file) return;
  stop();
  if (!resetWindow()) return;
  if (track.key === 'airpods') get('verified').checked = false;
  track.file.disabled = true;
  track.audio = null;
  track.clap = null;
  track.cursorTime = 0;
  track.status.textContent = 'Decoding ' + file.name + '…';
  redraw();
  try {
    if (file.size > 32 * 1024 * 1024) throw Error('Choose a short recording under 32 MiB.');
    const decoder = new OfflineAudioContext(1, 1, 24000);
    const audio = await decoder.decodeAudioData(await file.arrayBuffer());
    if (audio.duration > 300) throw Error('Choose a recording no longer than five minutes.');
    track.audio = audio;
    track.filename = file.name;
    track.status.textContent = file.name + ' · ' + audio.duration.toFixed(2) + ' s';
  } catch (error) {
    track.status.textContent = error.name === 'EncodingError'
      ? 'Could not decode this file. Try exporting it as PCM WAV.'
      : error.message;
  } finally {
    track.file.disabled = false;
    redraw();
  }
}

function resetWindow() {
  if (tracks.some(track => track.marks.length || track.reviewed.checked) &&
      !confirm('Reset the review window and clear the inhale marks?')) return false;
  reviewWindow = null;
  for (const track of tracks) {
    track.marks = [];
    track.reviewed.checked = false;
    track.waveform = null;
  }
  return true;
}

function span(track) {
  return reviewWindow?.duration ?? track.audio.duration;
}

function start(track) {
  return reviewWindow ? track.clap + reviewWindow.delay : 0;
}

function setCursor(track, time) {
  if (Number.isFinite(time)) {
    track.cursorTime = Math.min(span(track), Math.max(0, Math.round(time * 1000) / 1000));
  }
  track.cursor.value = track.cursorTime.toFixed(3);
  draw(track);
}

function commitCursor(track) {
  stop();
  if (!Number.isFinite(track.cursor.valueAsNumber)) {
    track.cursor.reportValidity();
    return false;
  }
  setCursor(track, track.cursor.valueAsNumber);
  return true;
}

function draw(track) {
  const {canvas} = track;
  const ctx = canvas.getContext('2d');
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  if (!track.audio) return;
  const duration = span(track);
  const mid = canvas.height / 2;
  if (!track.waveform) {
    const samples = track.audio.getChannelData(0);
    const rate = track.audio.sampleRate;
    const peaks = [];
    let max = 0;
    for (let x = 0; x < canvas.width; x++) {
      const lo = Math.floor((start(track) + x * duration / canvas.width) * rate);
      const hi = Math.min(samples.length, Math.ceil((start(track) + (x + 1) * duration / canvas.width) * rate));
      let low = 0;
      let high = 0;
      for (let i = lo; i < hi; i++) {
        low = Math.min(low, samples[i]);
        high = Math.max(high, samples[i]);
      }
      peaks.push([low, high]);
      max = Math.max(max, -low, high);
    }
    track.waveform = {peaks, gain: mid / (max || 1)};
  }
  ctx.fillStyle = '#527984';
  track.waveform.peaks.forEach(([low, high], x) => {
    const gain = track.waveform.gain;
    ctx.fillRect(x, mid - high * gain, 1, Math.max(1, (high - low) * gain));
  });
  ctx.fillStyle = '#117653';
  const marks = reviewWindow ? track.marks : track.clap === null ? [] : [track.clap];
  for (const time of marks) ctx.fillRect(time / duration * canvas.width, 0, 2, canvas.height);
  ctx.fillStyle = '#b34420';
  ctx.fillRect(Math.min(canvas.width - 2, track.cursorTime / duration * canvas.width), 0, 2, canvas.height);
}

async function play(track) {
  if (!commitCursor(track)) return;
  context ??= new AudioContext();
  const source = context.createBufferSource();
  const from = track.cursorTime;
  const remaining = span(track) - from;
  if (remaining <= 0) return;
  const current = {track, source, startedAt: null, from};
  playback = current;
  track.pause.disabled = false;
  try {
    await context.resume();
    if (playback !== current) return;
    source.buffer = track.audio;
    source.connect(context.destination);
    source.onended = () => {
      if (playback === current) {
        finishPlayback(current);
        setCursor(track, span(track));
      }
    };
    current.startedAt = context.currentTime;
    source.start(0, start(track) + from, remaining);
    function update() {
      if (playback !== current) return;
      setCursor(track, from + context.currentTime - current.startedAt);
      requestAnimationFrame(update);
    }
    requestAnimationFrame(update);
  } catch (error) {
    if (playback === current) finishPlayback(current);
    track.status.textContent = 'Playback error: ' + error.message;
  }
}

function finishPlayback(current) {
  playback = null;
  current.track.pause.disabled = true;
}

function stop() {
  if (!playback) return;
  const current = playback;
  finishPlayback(current);
  if (current.startedAt !== null) {
    current.source.stop();
    setCursor(current.track, current.from + context.currentTime - current.startedAt);
  }
}

function redraw() {
  for (const track of tracks) {
    track.cursor.disabled = track.play.disabled = !track.audio;
    track.setClap.disabled = !track.audio || !!reviewWindow;
    track.mark.disabled = track.reviewed.disabled = !reviewWindow;
    track.undo.disabled = !track.marks.length;
    track.markList.textContent = reviewWindow
      ? 'Inhale onsets (s): ' + (ordered(track).map(t => t.toFixed(3)).join(', ') || 'none marked')
      : track.clap === null ? '' : 'Clap at ' + track.clap.toFixed(3) + ' s';
    if (track.audio) setCursor(track, track.cursorTime);
    else draw(track);
  }
  get('align').disabled = !tracks.every(track => track.audio && track.clap !== null);
  get('align').textContent = reviewWindow ? 'Edit clap positions' : 'Align recordings';
  get('delay').disabled = get('duration').disabled = !!reviewWindow;
  if (!reviewWindow) {
    get('alignment').textContent = 'Load both files. In each waveform, select the same clap and click Set clap.';
  }
  report();
}

get('align').addEventListener('click', () => {
  stop();
  if (reviewWindow) {
    if (resetWindow()) redraw();
    return;
  }
  const delay = get('delay').valueAsNumber;
  const duration = get('duration').valueAsNumber;
  if (!Number.isFinite(delay) || delay < 0 || !Number.isFinite(duration) || duration < 1 || duration > 120) {
    get('alignment').textContent = 'Enter a nonnegative delay and a duration from 1 to 120 seconds.';
    return;
  }
  if (tracks.some(track => track.clap + delay + duration > track.audio.duration)) {
    get('alignment').textContent = 'At least one recording ends before this window. Shorten the duration or check the clap positions.';
    return;
  }
  reviewWindow = {delay, duration};
  for (const track of tracks) {
    track.waveform = null;
    track.cursorTime = 0;
  }
  get('alignment').textContent = 'Aligned ' + duration + ' s starting ' + delay + ' s after the clap. Cursor times now start at the review window.';
  redraw();
});

function ordered(track) {
  return track.marks.slice().sort((a, b) => a - b);
}

// Ordered matching maximizes the number of pairs inside the tolerance.
// With ties, prefer the pairing with the lowest total absolute time error.
function match(airpods, wired, tolerance) {
  const rows = airpods.length + 1;
  const columns = wired.length + 1;
  const table = Array.from({length: rows}, () => Array(columns));
  const empty = {count: 0, error: 0, pairs: null};
  for (let i = 0; i < rows; i++) table[i][0] = empty;
  for (let j = 0; j < columns; j++) table[0][j] = empty;
  const better = (a, b) => a.count > b.count || (a.count === b.count && a.error < b.error) ? a : b;
  for (let i = 1; i < rows; i++) {
    for (let j = 1; j < columns; j++) {
      let best = better(table[i - 1][j], table[i][j - 1]);
      const delta = Math.abs(airpods[i - 1] - wired[j - 1]);
      if (delta <= tolerance + 1e-9) {
        const previous = table[i - 1][j - 1];
        best = better(best, {
          count: previous.count + 1,
          error: previous.error + delta,
          pairs: {airpods: airpods[i - 1], wired: wired[j - 1], previous: previous.pairs},
        });
      }
      table[i][j] = best;
    }
  }
  const pairs = [];
  for (let pair = table[rows - 1][columns - 1].pairs; pair; pair = pair.previous) {
    pairs.push({airpods_s: pair.airpods, wired_s: pair.wired});
  }
  return pairs.reverse();
}

function report() {
  const output = get('report');
  get('download').disabled = true;
  if (!reviewWindow || !tracks.every(track => track.reviewed.checked)) {
    output.textContent = 'Mark one onset per inhale in each recording, then check both as reviewed.';
    return null;
  }
  const tolerance = get('tolerance').valueAsNumber;
  if (!Number.isFinite(tolerance) || tolerance < 0.01 || tolerance > 2) {
    output.textContent = 'Enter a match tolerance from 0.01 to 2 seconds.';
    return null;
  }
  const [airpods, wired] = tracks.map(track => {
    const inhales = ordered(track);
    return {
      filename: track.filename,
      clap_s: track.clap,
      window_start_s: start(track),
      inhale_onsets_s: inhales,
      breaths_per_minute: inhales.length * 60 / reviewWindow.duration,
    };
  });
  const pairs = match(airpods.inhale_onsets_s, wired.inhale_onsets_s, tolerance);
  const missed = wired.inhale_onsets_s.filter(t => !pairs.some(pair => pair.wired_s === t));
  const extra = airpods.inhale_onsets_s.filter(t => !pairs.some(pair => pair.airpods_s === t));
  const difference = airpods.breaths_per_minute - wired.breaths_per_minute;
  output.textContent = 'AirPods ' + airpods.breaths_per_minute.toFixed(1) + ' · Wired ' +
    wired.breaths_per_minute.toFixed(1) + ' breaths/min · ' + pairs.length + ' matched · ' +
    missed.length + ' wired-only · ' + extra.length + ' AirPods-only.';
  get('download').disabled = false;
  return {
    schema_version: 1,
    condition: get('condition').value,
    airpods_input_verified_by_reviewer: get('verified').checked,
    alignment: {method: 'single_manual_clap', delay_s: reviewWindow.delay, duration_s: reviewWindow.duration},
    match_tolerance_s: tolerance,
    airpods,
    wired,
    airpods_minus_wired_breaths_per_minute: difference,
    matched_inhales: pairs,
    wired_only_onsets_s: missed,
    airpods_only_onsets_s: extra,
  };
}

get('tolerance').addEventListener('input', report);
get('download').addEventListener('click', () => {
  const result = report();
  if (!result) return;
  const url = URL.createObjectURL(new Blob([JSON.stringify(result, null, 2) + '\n'], {type: 'application/json'}));
  const link = document.createElement('a');
  link.href = url;
  link.download = 'breath-pair-' + result.condition + '.json';
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
});
redraw();
