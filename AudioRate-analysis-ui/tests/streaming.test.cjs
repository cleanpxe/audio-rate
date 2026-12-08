'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),crypto=require('node:crypto'),fs=require('node:fs'),path=require('node:path');
const C=require('../src/core.js'),IO=require('../src/io.js'),W=require('../src/wav-stream.js');
const {wav,file,text}=require('./helpers.cjs');

test('incremental SHA-256 agrees with Node at padding and chunk boundaries',async()=>{
  for(const size of [0,1,55,56,63,64,65,524288,524289]){
    const bytes=Buffer.alloc(size,0x61),source={path:'data.bin',name:'data.bin',size,source:file('data.bin',bytes)};
    assert.equal(await IO.hashFile(source),crypto.createHash('sha256').update(bytes).digest('hex'));
  }
});

test('48 kHz schema example preserves nanoseconds and maps host/sample clocks without guessing units',async()=>{
  const metadata=fs.readFileSync(path.join(__dirname,'fixtures/schema-example.metadata.json'));
  const audio=wav([new Float64Array(96000).fill(.25)],48000),events=text('host_time_ns,label\n9223372037854000001,one second\n9223372036854000002,one nanosecond\n9223372035854000001,before\n9223372038854000001,exclusive end\n');
  const imported=await IO.readSelection([file('audio_A.wav',audio),file('metadata.json',metadata),file('events.csv',events)]),a=await IO.prepareAudio(imported,'audio_A.wav');
  assert.equal(a.sampleRate,48000);assert.equal(a.nativeRatePass,true);assert.equal(a.samples,undefined);
  assert.equal(a.metadata.audio_anchor.host_time_ns,'9223372036854000001');
  assert.deepEqual(a.events.map(e=>e.time_s),[1,1e-9,-1,2]);assert.deepEqual(a.events.map(e=>e.in_audio),[true,true,false,false]);
  assert.equal(a.events[0].mapping_basis,'audio_anchor_host_time_ns');assert.ok(!a.warnings.some(w=>w.includes('16 kHz')||w.includes('Outside the current')));
  assert.throws(()=>C.mapEvents([{sample_time:'528000'}],a.metadata,'audio_A.wav',48000,96000),/host_time_ns/);
  assert.throws(()=>C.mapEvents([{host_time_ns:Number('9223372037854000001')}],a.metadata,'audio_A.wav',48000,96000),/uint64/);
  assert.throws(()=>C.mapEvents([{host_time_ns:'1'}],{},'audio_A.wav',48000,96000),/audio_anchor/);
  const tricky=C.parseMetadataJSON('{"note":"host_time_ns: 9223372036854000001 \\"hi\\"", "audio_anchor":{"host_time_ns":9223372036854000001}}');assert.equal(typeof tricky.audio_anchor.host_time_ns,'string');
});

test('streamed stats and spectra match an independent full-array reference across block boundaries',async()=>{
  for(const [bits,format]of [[8,1],[16,1],[24,1],[32,1],[32,3],[64,3]]){
    const rate=48000,x=Float64Array.from({length:52816},(_,i)=>i%71===0?0:(i<24005?.25:-.5)),bytes=wav([x,new Float64Array(x.length).fill(.125)],rate,bits,format);
    const a=await IO.prepareAudio(await IO.readSelection([file('audio.wav',bytes)]),'audio.wav');
    const expected=C.parseWav(bytes.buffer).samples,rows=await IO.intervals(a,.137),reference=C.intervals(expected,rate,.137);
    assert.equal(rows.length,reference.length);
    for(let i=0;i<rows.length;i++)for(const key of ['rms_fs','peak_fs','dc_offset_fs','exact_zero_pct','near_full_scale_pct','zero_crossings_per_s'])assert.ok(Math.abs(rows[i][key]-reference[i][key])<1e-12,`${bits}/${format} ${key}`);
    const custom=await IO.customInterval(a,.09991,.23127,'custom'),ref=C.customInterval(expected,rate,.09991,.23127,'custom');assert.equal(custom.sample_count,ref.sample_count);assert.equal(custom.zero_crossings_per_s,ref.zero_crossings_per_s);
    const d=await IO.detail(a,custom),s=C.spectrum(expected,rate,custom.start_sample,custom.end_sample_exclusive);assert.equal(d.spectrum.length,s.length);
    for(let i=0;i<s.length;i++)assert.ok(Math.abs(d.spectrum[i].psd_fs2_hz-s[i].psd_fs2_hz)<1e-14);
    const other=await IO.prepareAudio(await IO.readSelection([file('audio.wav',bytes)]),'audio.wav',1);assert.equal((await IO.intervals(other,10))[0].rms_fs,.125);
  }
});

test('100-minute native 48 kHz WAV exceeds both old caps and the 512 MiB hash boundary with bounded reads',async()=>{
  const rate=48000,frames=rate*6000,dataBytes=frames*2,size=dataBytes+44;
  const header=wav([new Float64Array(8)],rate).slice(0,44),view=new DataView(header.buffer);view.setUint32(4,size-8,true);view.setUint32(40,dataBytes,true);
  let maxRead=0,reads=0;
  const source={name:'long.wav',size,arrayBuffer(){throw Error('Whole-file buffering is forbidden');},slice(start,end){
    assert.ok(end-start<=W.CHUNK_BYTES,'Every disk read must stay within 512 KiB');maxRead=Math.max(maxRead,end-start);reads++;
    return {arrayBuffer:async()=>{const b=new Uint8Array(end-start);for(let i=0;i<b.length;i++){const at=start+i;b[i]=at<44?header[at]:(at-44)%2?0x20:0;}return b.buffer;}};
  }};
  const a=await IO.prepareAudio(await IO.readSelection([source]),'long.wav');
  assert.equal(a.frames,288000000);assert.equal(a.duration,6000);assert.equal(a.sampleRate,48000);
  assert.equal(a.samples,undefined);assert.equal(a.file.bytes,undefined);assert.equal(a.reader.blocks.length,60000);assert.ok(maxRead<=524288);assert.ok(reads>2000);
  const rows=await IO.intervals(a,10);assert.equal(rows.length,600);assert.equal(rows[599].sample_count,480000);assert.equal(rows[599].rms_fs,.25);assert.equal(rows.reduce((sum,r)=>sum+r.sample_count,0),frames);
  const d=await IO.detail(a,rows[599]);assert.equal(d.envelope.length,100);assert.ok(d.waveform.length<=900);
  const expected=crypto.createHash('sha256').update(header),block=Buffer.alloc(524288);for(let i=1;i<block.length;i+=2)block[i]=0x20;
  for(let at=0;at<dataBytes;at+=block.length)expected.update(block.subarray(0,Math.min(block.length,dataBytes-at)));
  assert.equal(a.sha256,expected.digest('hex'));
});

test('native formats and metadata readbacks distinguish valid captures from mismatches',async()=>{
  for(const rate of [16000,48000]){
    const bytes=wav([new Float64Array(rate).fill(.25)],rate);
    const load=async sessionRate=>IO.prepareAudio(await IO.readSelection([file('audio_A.wav',bytes),file('metadata.json',text(JSON.stringify({readbacks:{session_sample_rate:sessionRate}})))]),'audio_A.wav');
    const valid=await load(rate);assert.equal(valid.scaffoldFormatPass,true);assert.ok(!valid.warnings.some(w=>/capture format|sample rate differs/.test(w)));
    assert.ok((await load(rate===16000?48000:16000)).warnings.some(w=>/sample rate differs/.test(w)));
  }
  const bytes=wav([new Float64Array(48),new Float64Array(48)],48000);
  const stereo=await IO.prepareAudio(await IO.readSelection([file('audio.wav',bytes)]),'audio.wav');
  assert.ok(stereo.warnings.some(w=>/mono PCM16/.test(w)));
});
