'use strict';
// Merge gate: point these variables at a real, de-identified native export.
// Do not replace the real metadata requirement with the synthetic schema example.
const test=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs/promises');
const C=require('../src/core.js'),W=require('../src/wav-stream.js'),IO=require('../src/io.js');
test('real native metadata.json (schema >= 2) and WAV header match the 48 kHz clock schema',async t=>{
  const metadataPath=process.env.AUDIORATE_REAL_METADATA,wavPath=process.env.AUDIORATE_REAL_WAV;
  if(!metadataPath||!wavPath){t.skip('Awaiting real bench metadata.json and native WAV on approved local storage.');return;}
  const metadata=C.parseMetadataJSON(await fs.readFile(metadataPath,'utf8'));assert.ok(Number.isInteger(metadata.schema_version)&&metadata.schema_version>=2,`schema_version ${metadata.schema_version} predates the clock schema (2)`);assert.ok(metadata.audio_anchor);assert.notEqual(metadata.data_origin,'synthetic_schema_example_not_a_native_app_export');
  assert.match(String(metadata.audio_anchor.host_time_ns),/^\d+$/);assert.match(String(metadata.audio_anchor.sample_time),/^-?\d+$/);
  const handle=await fs.open(wavPath,'r');try{
    const {size}=await handle.stat(),file={path:wavPath,size};
    const info=await W.parseHeader(file,async(f,start,end)=>{const bytes=Buffer.alloc(end-start);const result=await handle.read(bytes,0,bytes.length,start);assert.equal(result.bytesRead,bytes.length);return bytes;});
    assert.equal(info.sampleRate,48000);assert.ok(info.frames>0);assert.equal(metadata.readbacks.session_sample_rate,info.sampleRate);
    const events=[{host_time_ns:String(metadata.audio_anchor.host_time_ns),label:'anchor'}];assert.equal(C.mapEvents(events,metadata,IO.basename(metadata.audio?.file||wavPath),info.sampleRate,info.frames)[0].time_s,0);
  }finally{await handle.close();}
});
