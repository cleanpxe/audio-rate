'use strict';
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const M=require('../src/m4a.js'),IO=require('../src/io.js'),JSZip=require('../vendor/jszip.min.js');
const {file,text}=require('./helpers.cjs');
const fixture=name=>new Uint8Array(fs.readFileSync(path.join(__dirname,'fixtures',name)));
const ab=b=>b.buffer.slice(b.byteOffset,b.byteOffset+b.length);

test('real AAC and ALAC containers report codec tags and sample rates',()=>{
  const a=M.inspect(ab(fixture('tone-aac.m4a'))),b=M.inspect(ab(fixture('tone-alac.m4a')));
  assert.equal(a.codec_tag,'mp4a');assert.equal(a.reported_sample_rate_hz,44100);assert.equal(a.reported_channels,1);
  assert.equal(b.codec_tag,'alac');assert.equal(b.reported_sample_rate_hz,48000);assert.equal(b.compression,'lossless');
  assert.throws(()=>M.inspect(new Uint8Array(8).buffer),/metadata/);
});

test('decoder receives a copy at the requested rate; Float32 origin is recorded',async()=>{
  const bytes=fixture('tone-aac.m4a'),before=bytes.slice();let requested;
  class DecoderDouble {
    constructor(channels,length,rate){requested=rate;}
    async decodeAudioData(buffer){new Uint8Array(buffer).fill(0);return {sampleRate:requested,length:16,numberOfChannels:2,getChannelData:c=>new Float32Array(16).fill(c?.5:.25)};}
  }
  const a=await M.decode(bytes,1,DecoderDouble);assert.equal(requested,44100);assert.equal(a.samples[0],.5);assert.equal(a.bitDepth,null);assert.equal(a.decodedBitDepth,32);
  assert.equal(a.decodeInfo.resampling,'not_requested_at_container_rate');assert.equal(a.decodeInfo.source_pcm_equality_verified,false);assert.equal(a.scaffoldFormatPass,false);
  assert.deepEqual(bytes,before);
  await assert.rejects(M.decode(bytes,2,DecoderDouble),/channel/);
  await assert.rejects(M.decode(bytes,0,null),/no offline audio decoder/);
});

test('M4A folder and ZIP imports preserve bytes and withhold unverified event alignment',async()=>{
  const previous=globalThis.OfflineAudioContext;
  globalThis.OfflineAudioContext=class {
    constructor(c,n,rate){this.rate=rate;}
    async decodeAudioData(){return {sampleRate:this.rate,length:100,numberOfChannels:1,getChannelData:()=>new Float32Array(100).fill(.125)};}
  };
  try{
    const bytes=fixture('tone-alac.m4a'),events=text('sample_index,host_time,label\n0,100,clap\n');
    const c=await IO.readSelection([file('memo.m4a',bytes),file('events.csv',events)]),a=await IO.prepareAudio(c,'memo.m4a');
    assert.equal(a.sourceContainer,'M4A');assert.equal(a.mimeType,'audio/mp4');assert.equal(a.sampleRate,48000);assert.equal(a.events[0].time_s,null);assert.equal(a.events[0].mapping_basis,'M4A_timing_unverified');assert.deepEqual(await IO.readBytes(a.file),bytes);
    const zip=new JSZip();zip.file('Session/memo.m4a',bytes);const z=await zip.generateAsync({type:'uint8array'});
    const imported=await IO.readSelection([file('session.zip',z)]);assert.equal(imported.audioFiles[0].path,'Session/memo.m4a');
  }finally{if(previous)globalThis.OfflineAudioContext=previous;else delete globalThis.OfflineAudioContext;}
});

test('decode failure and rate mismatch are explicit',async()=>{
  const bytes=fixture('tone-aac.m4a');
  await assert.rejects(M.decode(bytes,0,class{decodeAudioData(){throw Error('unsupported')}}),/could not decode/);
  const a=await M.decode(bytes,0,class{async decodeAudioData(){return {sampleRate:48000,length:16,numberOfChannels:1,getChannelData:()=>new Float32Array(16)}}});
  assert.equal(a.sourceSampleRate,44100);assert.equal(a.sampleRate,48000);assert.equal(a.decodeInfo.resampling,'decoded_rate_differs_from_container');
});
