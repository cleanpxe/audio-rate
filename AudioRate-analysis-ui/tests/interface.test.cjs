'use strict';
// DOM/canvas doubles exercise code paths. These are not browser or visual tests.
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const Watch=require('../src/watch.js');
const C=require('../src/core.js'),IO=require('../src/io.js'),JSZip=require('../vendor/jszip.min.js');
const {wav,file}=require('./helpers.cjs');
const html=fs.readFileSync(path.join(__dirname,'../src/index.html'),'utf8');
function harness(standalone=false){
  const blobs=new Map(),downloads=[];let blobId=0;
  class Element {
    constructor(tag,attrs={}){this.tag=tag;this.attrs=attrs;this.type=attrs.type||'';this.value=attrs.value||'';this.className=attrs.class||'';this.dataset={};for(const[k,v]of Object.entries(attrs))if(k.startsWith('data-'))this.dataset[k.slice(5)]=v;this.children=[];this.style={setProperty(){}};this.classList={toggle(){},add(){},remove(){}};this.events={};this.textContent='';this.hidden='hidden'in attrs;}
    append(...children){this.children.push(...children)} replaceChildren(...children){this.children=children}
    setAttribute(k,v){this.attrs[k]=v} addEventListener(k,f){this.events[k]=f}
    getBoundingClientRect(){return {width:330,height:170}}
    getContext(){return new Proxy({},{get:(o,k)=>o[k]||(()=>{}),set:(o,k,v)=>(o[k]=v,true)})}
    toBlob(callback){callback(new Blob([Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2RqsAAAAASUVORK5CYII=','base64')],{type:'image/png'}))}
    click(){if(this.download)downloads.push({name:this.download,blob:blobs.get(this.href)})} remove(){} pause(){} play(){return Promise.resolve()}
  }
  const ids={};for(const m of html.matchAll(/<([a-z][a-z0-9-]*)\b([^>]*)>/gi)){const attrs={};for(const a of m[2].matchAll(/([\w-]+)(?:="([^"]*)")?/g))attrs[a[1]]=a[2]??'';if(attrs.id){assert.ok(!ids[attrs.id],'unique id');ids[attrs.id]=new Element(m[1],attrs);}}
  const descendants=n=>n.children.flatMap(c=>[c,...descendants(c)]);
  const doc={body:new Element('body'),addEventListener(){},createElement:t=>new Element(t),getElementById:id=>{assert.ok(ids[id],'Missing HTML id: '+id);return ids[id]},querySelectorAll:q=>q==='#comparisonGrid canvas'?descendants(ids.comparisonGrid).filter(n=>n.tag==='canvas'):[]};
  const context=vm.createContext({AudioRateCore:C,AudioRateIO:IO,AudioRateWatch:Watch,JSZip,document:doc,window:{addEventListener(){}},URL:{createObjectURL:b=>{const key='blob:test'+(++blobId);blobs.set(key,b);return key},revokeObjectURL(){}},Blob,TextEncoder,TextDecoder,console,setTimeout:(fn,delay)=>{if(!delay)queueMicrotask(fn);return 1},clearTimeout(){},devicePixelRatio:1});
  if(standalone){
    vm.runInContext('window=globalThis;addEventListener=()=>{};delete AudioRateCore;delete AudioRateIO;delete AudioRateWatch;delete JSZip;',context);
    const built=fs.readFileSync(path.join(__dirname,'../AudioRate-demo.html'),'utf8');
    for(const script of built.matchAll(/<script>([\s\S]*?)<\/script>/g))vm.runInContext(script[1],context);
  }else vm.runInContext(fs.readFileSync(path.join(__dirname,'../src/app.js'),'utf8'),context);
  return {ids,downloads,context,run:source=>vm.runInContext(source,context)};
}

test('actual WAV import populates comparison controls, custom intervals and derived exports',async()=>{
  const h=harness(),samples=Float64Array.from({length:25*16000},(_,i)=>.2*Math.sin(i*2*Math.PI*500/16000)),original=wav([samples]);
  h.context.input=[file('audio_A.wav',original)];await h.run('loadFiles(input)');
  assert.equal(h.run('state.audio.frames'),400000);assert.equal(h.ids.analysisContent.hidden,false);
  assert.equal(h.ids.comparisonGrid.children.length,3);assert.equal(h.ids.measurementRows.children.length,3);
  assert.equal(h.run('state.rows[2].duration_s'),5);
  h.ids.normalization.value='interval';h.ids.normalization.onchange();assert.match(h.ids.normalizationNote.textContent,/hides relative loudness/);
  h.ids.customStart.value='2';h.ids.customEnd.value='3';await h.ids.addCustom.onclick();assert.equal(h.run('state.selected.length'),4);
  await h.ids.addCustom.onclick();assert.equal(h.run('state.selected.length'),4);assert.match(h.ids.toast.textContent,/Deselect/);
  h.ids.exportMetrics.onclick();const metrics=await h.downloads.at(-1).blob.text();assert.match(metrics,/rms_dbfs/);assert.equal(C.parseCSV(metrics).length,4);
  await h.run('exportSamples(state.rows[3])');const exported=C.parseCSV(await h.downloads.at(-1).blob.text());assert.equal(exported.length,16000);assert.equal(exported[0].sample_index,'32000');
  h.ids.includeOriginal.checked=true;await h.ids.exportAnalysis.onclick();const blob=h.downloads.at(-1).blob,z=await JSZip.loadAsync(await blob.arrayBuffer());
  const manifest=JSON.parse(await z.file('audio_A_analysis/analysis.json').async('string'));assert.equal(manifest.selected_intervals.length,4);assert.equal(manifest.analysis.resampling,false);assert.equal(manifest.analysis.normalization,'interval');
  const copied=await z.file('audio_A_analysis/original/audio_A.wav').async('uint8array');assert.equal(await IO.hash(copied),await IO.hash(original));
  assert.equal(Object.keys(z.files).filter(n=>n.endsWith('.png')).length,20);
});

test('failed replacement preserves current audio; channel switching and interval sizing work',async()=>{
  const h=harness(),bytes=wav([new Float64Array(32000).fill(.25),new Float64Array(32000).fill(-.5)]);
  h.context.input=[file('stereo.wav',bytes)];await h.run('loadFiles(input)');const first=h.run('state.audio');
  h.context.bad=[file('bad.wav',new Uint8Array([0,1,2]))];await h.run('loadFiles(bad)');assert.equal(h.run('state.audio'),first);assert.match(h.ids.toast.textContent,/Import stopped/);
  h.ids.channel.value='1';await h.ids.channel.onchange();assert.equal((await h.run('state.audio.reader.smallSamples(0,1)'))[0],-.5);assert.equal(h.run('state.audio.channelIndex'),1);
  h.ids.intervalSeconds.value='.5';await h.ids.applyIntervals.onclick();assert.equal(h.run('state.rows.length'),4);assert.equal(h.run('state.rows[0].duration_s'),.5);
  h.ids.clearSelection.onclick();assert.equal(h.ids.compareEmpty.hidden,false);assert.equal(h.ids.comparisonGrid.children.length,0);
});

test('M4A interface exports decoded labels, rate provenance and unchanged original file',async()=>{
  const previous=globalThis.OfflineAudioContext;
  globalThis.OfflineAudioContext=class{constructor(c,n,rate){this.rate=rate;}async decodeAudioData(){return {sampleRate:this.rate,length:11025,numberOfChannels:1,getChannelData:()=>new Float32Array(11025).fill(.125)}}};
  try{
    const h=harness(),original=new Uint8Array(fs.readFileSync(path.join(__dirname,'fixtures/tone-aac.m4a')));
    h.context.input=[file('memo.m4a',original)];await h.run('loadFiles(input)');
    assert.equal(h.run('state.audio.sourceContainer'),'M4A');assert.match(h.ids.audioFormat.textContent,/M4A/);assert.match(h.ids.waveformNote.textContent,/Browser-decoded/);
    await h.run('exportSamples(state.rows[0])');const csv=await h.downloads.at(-1).blob.text();assert.match(csv,/decoded_amplitude_fs/);assert.doesNotMatch(csv,/raw_amplitude_fs/);
    h.ids.includeOriginal.checked=true;await h.ids.exportAnalysis.onclick();const z=await JSZip.loadAsync(await h.downloads.at(-1).blob.arrayBuffer());
    const manifest=JSON.parse(await z.file('memo_analysis/analysis.json').async('string'));assert.equal(manifest.source.container,'M4A');assert.equal(manifest.source.bit_depth,null);assert.equal(manifest.analysis.sample_origin,'browser_decoded_m4a');assert.equal(manifest.analysis.sample_rate_hz,44100);assert.notEqual(manifest.analysis.resampling,false);
    assert.ok(z.file('memo_analysis/window_0/decoded.png'));const copy=await z.file('memo_analysis/original/memo.m4a').async('uint8array');assert.equal(await IO.hash(copy),await IO.hash(original));
  }finally{if(previous)globalThis.OfflineAudioContext=previous;else delete globalThis.OfflineAudioContext;}
});

test('host API selects the requested recording; cancelled or corrupt handoffs preserve the current review',async()=>{
  const h=harness(),a=wav([new Float64Array(1600).fill(.125)]),b=wav([new Float64Array(1600).fill(.25)]);
  h.context.input=[file('audio_A.wav',a,'S01/audio_A.wav'),file('audio_B.wav',b,'S01/audio_B.wav')];
  const result=await h.run('window.AudioRateDashboard.importFiles(input,{preferredAudioPath:"S01/audio_B.wav"})');
  assert.equal(result.ok,true);assert.equal(result.path,'S01/audio_B.wav');assert.equal(h.run('window.AudioRateDashboard.getStatus().loaded_file'),'S01/audio_B.wav');
  assert.equal(h.run('analysisManifest().source.intake.mode'),'integration');const before=h.run('state.audio');
  assert.equal((await h.run('loadFiles(input,{origin:"watch",shouldCommit:()=>false})')).reason,'cancelled');assert.equal(h.run('state.audio'),before);
  h.context.expected=[{path:'S01/audio_A.wav',size_bytes:a.length,sha256:'0'.repeat(64)}];
  const failed=await h.run('loadFiles(input,{origin:"watch",expectedFiles:expected})');assert.equal(failed.ok,false);assert.match(failed.error,/SHA-256 mismatch/);assert.equal(h.run('state.audio'),before);
});

test('native 48 kHz interface exports nanosecond events and streaming analysis provenance',async()=>{
  const h=harness(),original=wav([new Float64Array(96000).fill(.25)],48000);
  const metadata=new Uint8Array(fs.readFileSync(path.join(__dirname,'fixtures/schema-example.metadata.json')));
  const events=new TextEncoder().encode('host_time_ns,label\n9223372037854000001,clap\n');
  h.context.input=[file('audio_A.wav',original),file('metadata.json',metadata),file('events.csv',events)];
  const result=await h.run('loadFiles(input)');assert.equal(result.ok,true);assert.equal(h.run('state.audio.samples'),undefined);assert.equal(h.run('state.audio.file.bytes'),undefined);assert.equal(h.run('state.audio.events[0].time_s'),1);
  assert.match(h.ids.waveformNote.textContent,/100 ms/);assert.equal(h.run('state.cache.size'),1);
  await h.ids.exportAnalysis.onclick();const zip=await JSZip.loadAsync(await h.downloads.at(-1).blob.arrayBuffer());
  const mapped=await zip.file('audio_A_analysis/mapped_events.csv').async('string');assert.match(mapped,/session_id,host_time_ns/);assert.match(mapped,/9223372037854000001/);
  const manifest=JSON.parse(await zip.file('audio_A_analysis/analysis.json').async('string'));assert.equal(manifest.session_id,'TEST_SYNTHETIC_SCHEMA_2');assert.equal(manifest.source.sample_rate_hz,48000);assert.equal(manifest.analysis.storage,'100ms_summaries_and_interval_statistics');assert.equal(manifest.analysis.wav_read_chunk_bytes,524288);assert.equal(manifest.analysis.waveform_bin_seconds,.1);assert.equal(manifest.analysis.whole_wav_sample_array,false);
});

test('built standalone HTML boots its embedded dependencies and imports a native WAV',async()=>{
  const h=harness(true),bytes=wav([new Float64Array(4800).fill(.25)],48000);
  h.context.input=[file('native.wav',bytes)];const result=await h.run('window.AudioRateDashboard.importFiles(input)');
  assert.equal(result.ok,true);assert.equal(result.sample_rate_hz,48000);assert.equal(h.run('state.audio.samples'),undefined);
  assert.equal(h.run('state.rows[0].rms_fs'),.25);assert.equal(h.run('window.AudioRateDashboard.version'),'0.6.0');assert.equal(h.ids.comparisonGrid.children.length,1);
});
