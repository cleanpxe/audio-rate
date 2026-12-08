'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const C=require('../src/core.js'),IO=require('../src/io.js'),JSZip=require('../vendor/jszip.min.js');
const {wav,file,text}=require('./helpers.cjs');

test('WAV channels, rates, precision and original bytes survive parsing',()=>{
  for(const [bits,format]of [[8,1],[16,1],[24,1],[32,1],[32,3],[64,3]]){
    const value=bits===32&&format===1?2147483646/2147483648:.25;
    const bytes=wav([new Float64Array(32).fill(value),new Float64Array(32).fill(-.5)],48000,bits,format),before=bytes.slice();
    const a=C.parseWav(bytes.buffer,0),b=C.parseWav(bytes.buffer,1);
    assert.equal(a.samples[0],value);assert.equal(b.samples[0],-.5);assert.equal(a.sampleRate,48000);assert.equal(a.frames,32);assert.equal(a.scaffoldFormatPass,false);
    assert.deepEqual(bytes,before);assert.throws(()=>C.parseWav(bytes.buffer,2),/channel/);
  }
  const invalid=wav([new Float64Array(8)],16000);assert.throws(()=>C.parseWav(invalid.buffer.slice(0,50)),/Truncated/);
});

test('intervals include final partial data; custom bounds snap to samples',()=>{
  const x=new Float64Array(25*16000).fill(.125),rows=C.intervals(x,16000,10);
  assert.equal(rows.length,3);assert.equal(rows[2].duration_s,5);assert.match(rows[2].flags,/partial/);
  assert.equal(rows.reduce((n,r)=>n+r.sample_count,0),x.length);
  const custom=C.customInterval(x,16000,.00004,.01004,'test');assert.equal(custom.start_sample,1);assert.equal(custom.end_sample_exclusive,161);
  assert.throws(()=>C.customInterval(x,16000,3,2,'bad'));assert.throws(()=>C.intervals(x,16000,0));
});

test('normalization preserves source data and distinguishes common versus per-interval gain',()=>{
  const x=Float64Array.from([.25,-.25,.5,-.5]),before=x.slice();
  assert.equal(C.normalizationGain('recording',.5,.25),2);assert.equal(C.normalizationGain('interval',.5,.25),4);
  assert.equal(C.normalizationGain('interval',0,0),1);
  const plot=C.waveEnvelope(x,1,0,2,2,4);assert.equal(plot[0][1],1);assert.deepEqual(x,before);
});

test('RMS, DC, clipping indicators and silence have defined numeric behavior',()=>{
  const x=Float64Array.from([1,-1,0,0]),m=C.measure(x,4,0,4);
  assert.equal(m.near_full_scale_pct,50);assert.equal(m.exact_zero_pct,50);assert.equal(m.dc_offset_fs,0);assert.equal(m.zero_crossings_per_s,1);
  assert.ok(Math.abs(m.rms_dbfs+3.01029995664)<1e-9);
  const silence=C.measure(new Float64Array(8),8,0,8);assert.equal(silence.rms_dbfs,null);assert.equal(silence.peak_dbfs,null);
  const psd=C.spectrum(new Float64Array(16),16000);assert.ok(psd.every(p=>p.psd_fs2_hz===0&&p.db===null));assert.equal(C.spectralMeasures(psd,16000).spectral_centroid_hz,null);
});

test('known sine has correct PSD integral, dominant frequency and spectral features',()=>{
  const x=Float64Array.from({length:16000},(_,i)=>.5*Math.sin(2*Math.PI*1000*i/16000)),p=C.spectrum(x,16000),s=C.spectralMeasures(p,16000);
  assert.equal(p.reduce((a,b)=>a.psd_fs2_hz>b.psd_fs2_hz?a:b).frequency_hz,1000);
  assert.ok(Math.abs(s.spectral_power_fs2-.125)<1e-10);assert.ok(Math.abs(s.spectral_centroid_hz-1000)<1e-8);
  assert.ok(s.rolloff_95_hz>=1000&&s.rolloff_95_hz<1032);
  assert.ok(Math.abs(s.band_0_200_pct+s.band_200_1000_pct+s.band_1000_4000_pct+s.band_4000_nyquist_pct-100)<1e-9);
  const short=new Float64Array(16);short.fill(1,3);const isolated=C.spectrum(short,16000,0,3);assert.ok(isolated.every(r=>r.psd_fs2_hz===0),'short FFT cannot leak samples from outside the interval');
});

test('RMS envelopes and event anchors respect interval and source boundaries',()=>{
  const x=new Float64Array(250).fill(.5),envelope=C.rmsEnvelope(x,1000,0,250);
  assert.equal(envelope.length,3);assert.equal(envelope[2].time_s,.225);assert.equal(envelope[2].rms_fs,.5);
  const events=[{sample_index:'16100',host_time:'501',label:'a'},{host_time:'502',label:'b'},{host_time:'',label:'c'}];
  const meta={audio:{file:'audio_A.wav'},audio_anchor:{host_time_ns:500000000000,sample_time:8146221572,sample_rate:16000}};
  const mapped=C.mapEvents([{host_time_ns:'501000000000'},{host_time_ns:'502000000000'}],meta,'audio_A.wav',16000,160000);assert.equal(mapped[0].time_s,1);assert.equal(mapped[1].time_s,2);
  assert.throws(()=>C.mapEvents([{host_time_ns:'501000000000'}],meta,'audio_B.wav',16000,160000),/audio.file/);
});

test('folder and ZIP imports verify checksums and retain exact source data',async()=>{
  const bytes=wav([new Float64Array(1600).fill(.25)]),metadata=text(JSON.stringify({audio:{file:'audio_A.wav'}}));
  const checksum=text(`${await IO.hash(bytes)}  audio_A.wav\n${await IO.hash(metadata)}  metadata.json\n`);
  const chosen=[file('audio_A.wav',bytes,'P07/audio_A.wav'),file('metadata.json',metadata,'P07/metadata.json'),file('checksums.sha256',checksum,'P07/checksums.sha256')];
  const imported=await IO.readSelection(chosen),audio=await IO.prepareAudio(imported,'P07/audio_A.wav');
  assert.equal(audio.integrity,'Checksum verified');assert.equal((await audio.reader.smallSamples(0,1))[0],.25);assert.equal(audio.samples,undefined);assert.deepEqual(await IO.readBytes(audio.file),bytes);
  const zip=new JSZip();for(const f of chosen)zip.file(f.webkitRelativePath,await f.arrayBuffer());const archive=await zip.generateAsync({type:'uint8array',compression:'DEFLATE'});
  const zipped=await IO.readSelection([file('session.zip',archive)]);assert.equal(zipped.audioFiles.length,1);assert.equal(zipped.covered.size,2);
  const corrupted=bytes.slice();corrupted[50]^=1;await assert.rejects(IO.readSelection([file('audio_A.wav',corrupted,'P07/audio_A.wav'),...chosen.slice(1)]),/Checksum mismatch/);
});

test('audio-only input is valid; ambiguous events and invalid metadata are reported',async()=>{
  const bytes=wav([new Float64Array(160).fill(.1)]);
  const audioOnly=await IO.prepareAudio(await IO.readSelection([file('any_name.wav',bytes)]),'any_name.wav');assert.equal(audioOnly.frames,160);assert.ok(audioOnly.warnings.some(w=>w.includes('No metadata')));
  const c=await IO.readSelection([file('a.wav',bytes),file('b.wav',bytes),file('events.csv',text('host_time,sample_index,label\n100,0,clap\n')),file('metadata.json',text('{bad json'))]);
  await assert.rejects(IO.prepareAudio(c,'a.wav'),/audio_anchor/);
  await assert.rejects(IO.readSelection([file('metadata.json',text('{}'))]),/No WAV/);
});
