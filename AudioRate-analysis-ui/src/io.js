/* Local file handles and bounded WAV reads; no network or source writes. */
(function(root,factory){if(typeof module==='object'&&module.exports)module.exports=factory(require('./core.js'),require('../vendor/jszip.min.js'),require('./m4a.js'),require('./wav-stream.js'),require('../vendor/sha256.js'));else root.AudioRateIO=factory(root.AudioRateCore,root.JSZip,root.AudioRateM4A,root.AudioRateWavStream,root.AudioRateSHA256);})(globalThis,function(C,JSZip,M4A,W,SHA256){
'use strict';
const LIMIT=8*1024*1024*1024,ZIP_LIMIT=128*1024*1024,SIDECAR_LIMIT=8*1024*1024,INLINE_LIMIT=16*1024*1024;
const basename=p=>p.split('/').at(-1),parent=p=>p.includes('/')?p.slice(0,p.lastIndexOf('/')+1):'';
const supported=p=>/\.(wav|m4a|csv|json)$/i.test(p)||basename(p)==='checksums.sha256';
function safePath(path){if(!path||path.startsWith('/')||/[\\:\0]/.test(path)||path.split('/').some(x=>x==='..'||x==='.'||x===''))throw Error('Unsafe file path.');return path;}
async function hash(bytes){return SHA256().update(bytes).digest('hex');}
async function readBytes(file,start=0,end=file.size){
  if(!Number.isSafeInteger(start)||!Number.isSafeInteger(end)||start<0||end>file.size||end<start)throw Error('Invalid byte range.');
  let bytes;
  if(file.bytes)bytes=file.bytes.subarray(start,end);
  else if(typeof file.source?.slice==='function')bytes=new Uint8Array(await file.source.slice(start,end).arrayBuffer());
  else throw Error('The file adapter must expose slice(start, end).arrayBuffer() for bounded reads.');
  if(bytes.length!==end-start)throw Error('Incomplete file read: '+file.path);return bytes;
}
async function hashFile(file,{check=()=>{},progress=()=>{}}={}){
  if(file.sha256)return file.sha256;const digest=SHA256();
  let chunks=0;for(let at=0;at<file.size;at+=W.CHUNK_BYTES){check();const bytes=await readBytes(file,at,Math.min(file.size,at+W.CHUNK_BYTES));
    // The SHA implementation expands input into JS number arrays. Feed smaller
    // slices so those scratch arrays stay small even between garbage collections.
    for(let offset=0;offset<bytes.length;offset+=2048)digest.update(bytes.subarray(offset,offset+2048));progress(Math.min(1,(at+W.CHUNK_BYTES)/file.size));if(++chunks%8===0)await new Promise(resolve=>globalThis.setTimeout(resolve,0));}
  check();const result=digest.digest('hex');file.sha256=result;return result;
}
async function readText(file){if(file.size>SIDECAR_LIMIT)throw Error(file.name+' exceeds the 8 MiB text limit.');return new TextDecoder().decode(await readBytes(file));}
async function readSelection(selection,options={}){
  const chosen=Array.from(selection);if(!chosen.length)throw Error('Choose a WAV, M4A, session folder, or ZIP.');
  if(chosen.length>64)throw Error('Select one session with at most 64 files.');
  if(chosen.some(f=>!Number.isSafeInteger(f.size)||f.size<0)||chosen.reduce((sum,f)=>sum+f.size,0)>LIMIT)throw Error('Select one session up to 8 GiB.');
  const files=[],warnings=[];
  function add(path,entry){safePath(path);if(files.some(f=>f.path===path))throw Error('Duplicate file path: '+path);files.push({path,name:basename(path),...entry});}
  if(chosen.some(f=>/\.zip$/i.test(f.name))){
    if(chosen.length!==1)throw Error('Choose one ZIP at a time, or select the unpacked files together.');
    if(chosen[0].size>ZIP_LIMIT)throw Error('Large session ZIP: extract it on your computer, then choose the unpacked folder. WAV files use bounded reads.');
    const bytes=await chosen[0].arrayBuffer();C.inspectZip(bytes,ZIP_LIMIT);const zip=await JSZip.loadAsync(bytes,{checkCRC32:true});
    for(const entry of Object.values(zip.files)){
      if(entry.dir)continue;const path=safePath(entry.unsafeOriginalName||entry.name);
      if(path.startsWith('__MACOSX/')||basename(path).startsWith('.'))continue;
      if(!supported(path)){warnings.push('Skipped unsupported file: '+path);continue;}
      const payload=await entry.async('uint8array');add(path,{bytes:payload,size:payload.length});
    }
    warnings.push('Small ZIP compatibility import retains expanded source bytes. Use an unpacked folder for bounded-memory session imports.');
  }else{
    for(const source of chosen){const path=source.webkitRelativePath||source.name;
      if(basename(path).startsWith('.'))continue;if(!supported(path)){warnings.push('Skipped unsupported file: '+path);continue;}
      if(typeof source.slice==='function')add(path,{source,size:source.size});
      else {if(source.size>INLINE_LIMIT)throw Error('Large file adapters must implement slice(start,end).arrayBuffer().');const bytes=new Uint8Array(await source.arrayBuffer());if(bytes.length!==source.size)throw Error('File size changed during import.');add(path,{bytes,size:bytes.length});}
    }
  }
  const audioFiles=files.filter(f=>/\.(wav|m4a)$/i.test(f.name));if(!audioFiles.length)throw Error('No WAV or M4A found. Select an exported audio file, or its session folder/ZIP.');
  const manifests=files.filter(f=>f.name==='checksums.sha256'),covered=new Set();
  for(const manifest of manifests){const text=(await readText(manifest)).trim(),seen=new Set();
    for(const line of text?text.split(/\r?\n/):[]){const match=line.match(/^([a-fA-F0-9]{64})\s+\*?(.+)$/);if(!match)throw Error('Malformed checksum list: '+manifest.path);
      const path=parent(manifest.path)+safePath(match[2]);if(seen.has(path))throw Error('Duplicate checksum: '+path);seen.add(path);
      const file=files.find(f=>f.path===path);if(!file){warnings.push('Checksum target missing: '+path);continue;}
      if(await hashFile(file,options)!==match[1].toLowerCase())throw Error('Checksum mismatch: '+path);covered.add(path);
    }
  }
  if(!manifests.length)warnings.push('No checksum list supplied; source hashes will be recorded for future comparison.');
  for(const file of audioFiles)if(manifests.length&&!covered.has(file.path))warnings.push('No verified checksum for '+file.path);
  return {files,audioFiles,warnings,covered,importedUTC:new Date().toISOString()};
}
async function prepareAudio(collection,path,channel=0,options={}){
  const file=collection.audioFiles.find(f=>f.path===path);if(!file)throw Error('Audio file not found.');
  const isM4A=/\.m4a$/i.test(file.name);let parsed;
  if(isM4A){if(file.size>INLINE_LIMIT)throw Error('Large M4A needs an exported PCM WAV for bounded-memory analysis. M4A preview is limited to 16 MiB.');parsed=await M4A.decode(await readBytes(file),channel);}
  else {const info=await W.parseHeader(file,readBytes),reader=new W.Reader(file,info,readBytes,channel);await reader.summarize(options);parsed={...info,reader,channelIndex:channel,sourceContainer:'WAV',mimeType:'audio/wav',analysisStorage:'100ms_summaries_and_interval_statistics',overview:reader.overview()};}
  const folder=parent(path),warnings=[...collection.warnings];let metadata={},events=[];
  const metadataFile=collection.files.find(f=>f.path===folder+'metadata.json');
  if(metadataFile){try{metadata=C.parseMetadataJSON(await readText(metadataFile));if(!metadata||Array.isArray(metadata)||typeof metadata!=='object')throw Error('Expected an object');}catch(e){metadata={};warnings.push('metadata.json could not be read: '+e.message);}}
  else warnings.push('No metadata.json accompanies this recording. Capture settings cannot be checked here.');
  const eventFile=collection.files.find(f=>f.path===folder+'events.csv');
  if(eventFile){try{events=C.parseCSV(await readText(eventFile),10000);}catch(e){warnings.push('events.csv: '+e.message);}}
  if(!isM4A&&!parsed.scaffoldFormatPass)warnings.push('Outside the capture format: mono PCM16 at 16 or 48 kHz. Analysis preserves the WAV format.');
  if(!isM4A&&metadata.readbacks?.session_sample_rate!==undefined&&metadata.readbacks.session_sample_rate!==parsed.sampleRate)warnings.push('WAV sample rate differs from metadata.readbacks.session_sample_rate.');
  if(metadata.data_origin==='synthetic_ui_demo')warnings.push('This file is labeled SYNTHETIC in the supplied metadata. It is not participant data.');
  if(isM4A){warnings.push('M4A uses whole-file browser decoding with preview limits; use native PCM WAV for long sessions. The source file is preserved; decoded samples are not verified raw microphone PCM.');warnings.push(`Container: ${parsed.sourceInfo.codec_label}. Analysis: ${parsed.sampleRate} Hz. Container-reported rate: ${parsed.sourceSampleRate??'unknown'} Hz. Decoder timing and resampling are not independently verified.`);if(events.length)warnings.push('M4A event marks remain unmapped: codec delay, edits and decoded sample indices must be reconciled before alignment.');}
  let mappingMetadata=metadata;
  if(events.length&&!metadata?.audio?.file&&collection.audioFiles.filter(f=>parent(f.path)===folder).length>1){warnings.push('Multiple WAVs share unbound event marks. Their timing is shown as unmapped.');mappingMetadata={...metadata,audio:{...metadata.audio,file:'__unbound_events__'}};}
  const mapped=isM4A?events.map(e=>({...e,time_s:null,mapping_basis:'M4A_timing_unverified',in_audio:false})):C.mapEvents(events,mappingMetadata,file.name,parsed.sampleRate,parsed.frames);
  if(mapped.some(e=>!e.in_audio))warnings.push('Some event marks cannot be placed inside this recording; see their mapping status below.');
  return {...parsed,file,metadata,events:mapped,warnings,sha256:await hashFile(file,options),integrity:collection.covered.has(path)?'Checksum verified':'Hash recorded; no verified source checksum'};
}
const intervals=(a,seconds)=>a.reader?a.reader.intervals(seconds):Promise.resolve(C.intervals(a.samples,a.sampleRate,seconds));
const customInterval=(a,start,end,id)=>a.reader?a.reader.custom(start,end,id):Promise.resolve(C.customInterval(a.samples,a.sampleRate,start,end,id));
async function detail(a,row){
  if(a.reader)return a.reader.detail(row);
  const start=row.start_sample,end=row.end_sample_exclusive,spectrum=C.spectrum(a.samples,a.sampleRate,start,end),count=end-start;let n=512;while(n>count&&n>8)n>>=1;const cols=Math.min(200,Math.max(1,Math.floor(count/128))),columns=[];
  for(let i=0;i<cols;i++){const at=start+Math.floor(Math.max(0,count-n)*i/Math.max(1,cols-1)),p=C.fftPower(a.samples,at,n,end);columns.push({time_s:(at+n/2)/a.sampleRate,power_fs2_hz:Float64Array.from(p.power,(v,k)=>v/(a.sampleRate*p.energy)*(k===0||k===n/2?1:2))});}
  return {waveform:C.waveEnvelope(a.samples,a.sampleRate,start,end),spectrum,spectral:C.spectralMeasures(spectrum,a.sampleRate),envelope:C.rmsEnvelope(a.samples,a.sampleRate,start,end),spectrogram:{fft_size:n,columns}};
}
async function *sampleChunks(a,start,end){if(a.reader)yield* a.reader.samples(start,end);else for(let i=start;i<end;i+=65536)yield {start:i,samples:a.samples.subarray(i,Math.min(end,i+65536))};}
function sourceBlob(file,type){if(file.source instanceof Blob)return file.source;if(file.source?.blob instanceof Blob)return file.source.blob;if(file.bytes)return new Blob([file.bytes],{type});return null;}
return {readSelection,prepareAudio,hash,hashFile,readBytes,intervals,customInterval,detail,sampleChunks,sourceBlob,LIMIT,ZIP_LIMIT,INLINE_LIMIT,basename,parent};
});
