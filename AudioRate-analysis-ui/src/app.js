'use strict';
const C=AudioRateCore,IO=AudioRateIO,$=id=>document.getElementById(id);
const state={collection:null,audio:null,rows:[],selected:[],cache:new Map(),normalization:'recording',seconds:10,filePeak:0,busy:false,url:null,customId:0,playEnd:null};
const colors=['#087b65','#526fb5','#b77239','#975699'];
const fmt=(x,n=2)=>x===null||x===undefined||!Number.isFinite(Number(x))?'—':Number(x).toFixed(n);
const decibel=x=>x===null?'−∞':fmt(x,1);
const bytesLabel=n=>n<1024?`${n} B`:n<1048576?`${(n/1024).toFixed(1)} KB`:`${(n/1048576).toFixed(1)} MB`;
const nextPaint=()=>new Promise(resolve=>setTimeout(resolve,0));
let toastTimer=null,resizeTimer=null;
function node(tag,text,className){const n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(className)n.className=className;return n;}
function toast(message,error=false){$('toast').textContent=message;$('toast').hidden=false;$('toast').classList.toggle('error',error);clearTimeout(toastTimer);toastTimer=setTimeout(()=>$('toast').hidden=true,7000);}
function setBusy(value,message){state.busy=value;for(const id of ['openFiles','openFolder','emptyOpen','audioFile','channel','applyIntervals','addCustom','normalization','clearSelection','exportMetrics','exportAnalysis','downloadOriginal'])$(id).disabled=value;document.querySelectorAll('.sample-export,.interval-picker button,#measurementRows input').forEach(n=>n.disabled=value);if(message)$('statusText').textContent=message;}
function download(value,name,type='application/octet-stream'){const blob=value instanceof Blob?value:new Blob([value],{type});const url=URL.createObjectURL(blob),a=node('a');a.href=url;a.download=name;document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),3000);}
const cleanName=s=>s.replace(/[^A-Za-z0-9_.-]/g,'_').slice(0,90)||'audio';
function selectedRows(){return state.selected.map(id=>state.rows.find(r=>r.id===id)).filter(Boolean);}
function derived(row){const detail=state.cache.get(row.id);if(!detail)throw Error('Interval detail is not ready.');return detail;}
async function cacheFor(audio,rows,check=()=>{}){const cache=new Map();for(const row of rows){check();cache.set(row.id,await IO.detail(audio,row));}return cache;}
function gain(row){return C.normalizationGain(state.normalization,state.filePeak,row.peak_fs);}

$('openFiles').onclick=$('emptyOpen').onclick=()=>$('filesInput').click();
$('openFolder').onclick=()=>$('folderInput').click();
for(const id of ['filesInput','folderInput'])$(id).onchange=e=>{const files=Array.from(e.target.files);e.target.value='';if(files.length)loadFiles(files);};
document.addEventListener('dragover',e=>{e.preventDefault();document.body.classList.add('drag-active')});
document.addEventListener('dragleave',e=>{if(!e.relatedTarget)document.body.classList.remove('drag-active')});
document.addEventListener('drop',e=>{e.preventDefault();document.body.classList.remove('drag-active');if(e.dataTransfer.files.length)loadFiles(e.dataTransfer.files)});
async function loadFiles(files,options={}){if(state.busy)return {ok:false,reason:'busy'};if(options.origin!=='watch')autoWatcher.stop('Auto-import stopped for manual or app-directed review.');setBusy(true,'Reading your selected files…');try{
  const check=()=>{if(options.shouldCommit&&!options.shouldCommit()){const e=Error('Import cancelled');e.name='AbortError';throw e;}};
  const ioOptions={check,progress:p=>{$('statusText').textContent='Reading source bytes… '+Math.round(p*100)+'%';}};
  const collection=await IO.readSelection(files,ioOptions);
  await AudioRateWatch.verifyExpected(collection,options.expectedFiles,IO.hashFile,ioOptions);
  if(options.shouldCommit&&!options.shouldCommit())return {ok:false,reason:'cancelled'};
  const preferred=options.preferredAudioPath||collection.audioFiles[0].path;
  const audio=await IO.prepareAudio(collection,preferred,0,ioOptions);
  const rows=await IO.intervals(audio,state.seconds);
  const cache=await cacheFor(audio,rows.slice(0,3),check);
  if(options.shouldCommit&&!options.shouldCommit())return {ok:false,reason:'cancelled'};
  collection.intake={mode:options.origin||'manual',imported_utc:new Date().toISOString(),handoff:options.handoff||null};
  if(options.origin==='watch'&&!options.expectedFiles)audio.warnings.unshift('Auto-import used file-size/time stability only. Recording completion was not verified by a ready marker.');
  state.collection=collection;commitAudio(audio,rows,cache);
  const result={ok:true,path:audio.file.path,source_sha256:audio.sha256,sample_rate_hz:audio.sampleRate,channels:audio.channels,duration_s:audio.duration};
  toast(options.origin==='watch'?'New recording imported automatically: '+audio.file.name:'Recording loaded. All plots use samples from your selected audio file.');
  if(typeof CustomEvent==='function'&&typeof window.dispatchEvent==='function')window.dispatchEvent(new CustomEvent('audiorate:imported',{detail:result}));
  return result;
}catch(e){if(e.name==='AbortError')return {ok:false,reason:'cancelled'};toast('Import stopped: '+e.message,true);return {ok:false,reason:'import_error',error:e.message};}finally{setBusy(false,state.audio?'Local analysis · original file preserved':'Waiting for a recording');}}
function commitAudio(audio,rows,cache){
  $('playback').pause();if(state.url)URL.revokeObjectURL(state.url);
  state.audio=audio;state.rows=rows;state.selected=rows.slice(0,3).map(r=>r.id);state.cache=cache;state.customId=0;state.playEnd=null;
  state.filePeak=rows.reduce((max,r)=>Math.max(max,r.peak_fs),0);
  const source=IO.sourceBlob(audio.file,audio.mimeType||'audio/wav');state.url=source?URL.createObjectURL(source):null;$('playback').src=state.url||'';
  $('includeOriginal').disabled=audio.file.size>IO.INLINE_LIMIT;if($('includeOriginal').disabled)$('includeOriginal').checked=false;
  $('emptyState').hidden=true;$('analysisContent').hidden=false;
  $('audioFile').replaceChildren(...state.collection.audioFiles.map(f=>{const opt=node('option',f.path);opt.value=f.path;return opt}));$('audioFile').value=audio.file.path;
  $('channel').replaceChildren(...Array.from({length:audio.channels},(_,i)=>{const opt=node('option','Channel '+(i+1));opt.value=i;return opt}));$('channel').value=audio.channelIndex;
  $('recordingTitle').textContent=audio.file.name;$('duration').textContent=fmt(audio.duration,2)+' s';$('sampleRate').textContent=audio.sampleRate.toLocaleString()+' Hz';$('audioFormat').textContent=audio.sourceContainer==='M4A'?`${audio.channels} ch · M4A / ${audio.sourceInfo.codec_tag}`:`${audio.channels} ch · ${audio.format===3?'Float':'PCM'}${audio.bitDepth}`;
  $('waveformNote').textContent=audio.sourceContainer==='M4A'?'Browser-decoded M4A amplitude at the displayed analysis rate. This is not verified raw microphone PCM. Lossy detail cannot be recovered. Playback uses the original M4A and all channels.':'WAV display: 100 ms min/max summaries, not individual sample traces. Measurements use every original sample; spectra read short windows at the native rate. Playback uses the original file and all channels.';$('sampleCount').textContent=audio.frames.toLocaleString();$('integrityBadge').textContent=audio.integrity;
  $('customStart').value=0;$('customEnd').value=Math.min(state.seconds,audio.duration);$('customStart').max=$('customEnd').max=audio.duration;
  $('warnings').replaceChildren();if(audio.warnings.length){const ul=node('ul');audio.warnings.forEach(w=>ul.append(node('li',w)));$('warnings').append(ul);}
  renderSession();renderIntervals();
}
async function chooseAudio(){if(state.busy||!state.collection)return;setBusy(true,'Analyzing the selected audio…');const path=$('audioFile').value,channel=path===state.audio.file.path?+$('channel').value:0;try{
  const audio=await IO.prepareAudio(state.collection,path,channel),rows=await IO.intervals(audio,state.seconds),cache=await cacheFor(audio,rows.slice(0,3));commitAudio(audio,rows,cache);
}catch(e){$('audioFile').value=state.audio.file.path;$('channel').value=state.audio.channelIndex;toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}}
$('audioFile').onchange=$('channel').onchange=chooseAudio;
$('applyIntervals').onclick=async()=>{if(!state.audio||state.busy)return;setBusy(true,'Building intervals…');await nextPaint();try{const seconds=+$('intervalSeconds').value,rows=await IO.intervals(state.audio,seconds),cache=await cacheFor(state.audio,rows.slice(0,3));state.seconds=seconds;state.rows=rows;state.selected=rows.slice(0,3).map(r=>r.id);state.cache=cache;renderIntervals();toast('Intervals updated. Custom ranges were reset.');}catch(e){toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}};
$('normalization').onchange=()=>{state.normalization=$('normalization').value;$('normalizationNote').textContent=state.normalization==='recording'?'One gain preserves amplitude differences between intervals. Normalization changes the derived view only; it is not denoising.':'Each interval is scaled to its own peak. This hides relative loudness differences; compare the raw plots and RMS measurements for intensity changes.';renderComparisons();};
$('addCustom').onclick=async()=>{
  if(!state.audio||state.busy)return;if(state.selected.length>=4){toast('Deselect an interval first; compare up to four at a time.',true);return;}
  setBusy(true,'Reading custom interval…');try{const row=await IO.customInterval(state.audio,+$('customStart').value,+$('customEnd').value,'custom_'+(++state.customId)),detail=await IO.detail(state.audio,row);state.rows.push(row);state.cache.set(row.id,detail);state.selected.push(row.id);renderIntervals();}catch(e){toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}
};
$('clearSelection').onclick=()=>{state.selected=[];state.cache.clear();renderIntervals();};
async function toggleInterval(id){
  if(state.busy)return;const index=state.selected.indexOf(id);
  if(index>=0){state.selected.splice(index,1);state.cache.delete(id);renderIntervals();return;}
  if(state.selected.length>=4){toast('Compare up to four intervals. Deselect one to choose another.',true);renderIntervals();return;}
  setBusy(true,'Reading interval detail…');try{const row=state.rows.find(r=>r.id===id),detail=await IO.detail(state.audio,row);state.cache.set(id,detail);state.selected.push(id);renderIntervals();}catch(e){toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}
}
function renderIntervals(){
  $('intervalPicker').replaceChildren(...state.rows.map(r=>{const button=node('button',`${fmt(r.start_s,1)}–${fmt(r.end_s,1)} s${r.kind==='custom'?' · custom':''}`);button.setAttribute('aria-pressed',state.selected.includes(r.id));button.onclick=()=>toggleInterval(r.id);return button;}));
  $('measurementRows').replaceChildren(...state.rows.map(r=>{const tr=node('tr');tr.classList.toggle('selected',state.selected.includes(r.id));const cell=node('td'),check=node('input');check.type='checkbox';check.checked=state.selected.includes(r.id);check.setAttribute('aria-label',`Compare ${fmt(r.start_s)} to ${fmt(r.end_s)} seconds`);check.onchange=()=>toggleInterval(r.id);cell.append(check);tr.append(cell);[`${fmt(r.start_s,2)}–${fmt(r.end_s,2)}`,decibel(r.rms_dbfs),decibel(r.peak_dbfs),fmt(r.dc_offset_fs,5),fmt(r.near_full_scale_pct,3)+'%',fmt(r.exact_zero_pct,3)+'%',r.flags||'—'].forEach(v=>tr.append(node('td',v)));return tr;}));
  $('selectionCount').textContent=`${state.selected.length} / 4 intervals selected · ${state.rows.length} intervals available. Scroll horizontally to compare on smaller screens.`;
  renderOverview();renderComparisons();
}

function canvasEnv(canvas){const rect=canvas.getBoundingClientRect();if(!rect.width)return null;const dpr=Math.min(globalThis.devicePixelRatio||1,2);canvas.width=Math.round(rect.width*dpr);canvas.height=Math.round(rect.height*dpr);const ctx=canvas.getContext('2d');ctx.scale(dpr,dpr);ctx.fillStyle='#fff';ctx.fillRect(0,0,rect.width,rect.height);return {ctx,w:rect.width,h:rect.height};}
function plot(canvas,points,{xmin=0,xmax=1,ymin=-1,ymax=1,xlabel='Time / s',ylabel='FS',color='#087b65',bands=[],marks=[]}={}){
  const env=canvasEnv(canvas);if(!env)return;const {ctx:c,w,h}=env,p={l:48,r:12,t:17,b:35};
  const X=x=>p.l+(x-xmin)/(xmax-xmin||1)*(w-p.l-p.r),Y=y=>h-p.b-(y-ymin)/(ymax-ymin||1)*(h-p.t-p.b);
  c.font='9px ui-monospace,monospace';c.lineWidth=1;
  for(const b of bands){c.fillStyle=b.color+'15';c.fillRect(X(b.start),p.t,Math.max(1,X(b.end)-X(b.start)),h-p.t-p.b);}
  for(let i=0;i<5;i++){const y=ymin+(ymax-ymin)*i/4;c.strokeStyle='#e8eee4';c.beginPath();c.moveTo(p.l,Y(y));c.lineTo(w-p.r,Y(y));c.stroke();c.fillStyle='#78907e';c.textAlign='right';const label=Math.abs(y)<.01&&y!==0?y.toExponential(1):fmt(y,Math.abs(ymax)<=2?2:0);c.fillText(label,p.l-6,Y(y)+3);const x=xmin+(xmax-xmin)*i/4;c.textAlign='center';c.fillText(fmt(x,xlabel.includes('Hz')?0:1),X(x),h-20);}
  c.fillStyle='#78907e';c.textAlign='left';c.fillText(ylabel,p.l,10);c.textAlign='center';c.fillText(xlabel,(p.l+w-p.r)/2,h-4);
  c.save();c.beginPath();c.rect(p.l,p.t,w-p.l-p.r,h-p.t-p.b);c.clip();c.strokeStyle=color;c.beginPath();
  for(let i=0;i<points.length;i++){const [x,lo,hi]=points[i];if(hi!==undefined){c.moveTo(X(x),Y(lo));c.lineTo(X(x),Y(hi));}else if(i===0)c.moveTo(X(x),Y(lo));else c.lineTo(X(x),Y(lo));}c.stroke();
  for(const mark of marks){c.strokeStyle='#b07844';c.setLineDash([3,3]);c.beginPath();c.moveTo(X(mark.time_s),p.t);c.lineTo(X(mark.time_s),h-p.b);c.stroke();}c.setLineDash([]);c.restore();
}
function renderOverview(){if(!state.audio)return;const a=state.audio,range=state.filePeak?state.filePeak*1.1:1;plot($('overviewCanvas'),(a.reader?a.overview:C.waveEnvelope(a.samples,a.sampleRate,0,a.frames,1600)),{xmax:a.duration,ymin:-range,ymax:range,ylabel:a.sourceContainer==='M4A'?'Decoded amplitude / FS':'Raw amplitude / FS',bands:selectedRows().map((r,i)=>({start:r.start_s,end:r.end_s,color:colors[i]})),marks:a.events.filter(e=>e.in_audio).slice(0,200)});}
function spectrogram(canvas,row){
  const env=canvasEnv(canvas);if(!env)return;const {ctx:c,w,h}=env,a=state.audio,p={l:43,r:10,t:17,b:35};
  const data=derived(row).spectrogram,n=data.fft_size,cols=data.columns.length,bins=n/2+1;
  for(let col=0;col<cols;col++){
    for(let k=0;k<bins;k++){const power=data.columns[col].power_fs2_hz[k],db=10*Math.log10(Math.max(power,1e-15)),level=Math.max(0,Math.min(1,(db+100)/80));c.fillStyle=`rgb(${Math.round(18+237*level**1.6)},${Math.round(12+194*level**3)},${Math.round(40+80*Math.sin(level*Math.PI))})`;c.fillRect(p.l+col*(w-p.l-p.r)/cols,p.t+(bins-1-k)*(h-p.t-p.b)/bins,Math.ceil((w-p.l-p.r)/cols)+1,Math.ceil((h-p.t-p.b)/bins)+1);}
  }
  c.fillStyle='#78907e';c.font='9px ui-monospace,monospace';c.textAlign='right';for(let i=0;i<3;i++)c.fillText(fmt(a.sampleRate/2000*i/2,1)+'k',p.l-5,h-p.b-(h-p.b-p.t)*i/2+3);c.textAlign='left';c.fillText('Hz',p.l,10);c.textAlign='center';for(let i=0;i<3;i++)c.fillText(fmt(row.duration_s*i/2,1),p.l+(w-p.l-p.r)*i/2,h-20);c.fillText('Time within interval / s',(p.l+w-p.r)/2,h-4);
}
function renderComparisons(){
  const rows=selectedRows();$('comparisonGrid').replaceChildren();$('comparisonGrid').style.setProperty('--count',Math.max(1,rows.length));$('compareEmpty').hidden=rows.length>0;
  const a=state.audio;if(!a)return;const rawRange=state.filePeak?state.filePeak*1.1:1,timeMax=Math.max(.001,...rows.map(r=>r.duration_s));
  rows.forEach((row,index)=>{
    const card=node('article',undefined,'comparison-card'),title=node('div',undefined,'interval-title'),label=node('div'),play=node('button','▶ Listen');label.append(node('h3',`${fmt(row.start_s,2)}–${fmt(row.end_s,2)} s`),node('p',`${row.sample_count.toLocaleString()} samples · ${row.kind==='custom'?'custom interval':row.flags.includes('partial')?'partial interval':'regular interval'}`));play.onclick=()=>playInterval(row);title.append(label,play);card.append(title);
    const charts={};
    for(const [key,title,unit,note]of [['raw',a.sourceContainer==='M4A'?'Decoded audio':'Raw audio',a.sourceContainer==='M4A'?'M4A → PCM':'100 ms min/max','Shared amplitude scale across intervals'],['normalized','Normalized audio','Peak scaling',`Gain ×${fmt(gain(row),3)} · ${state.normalization==='recording'?'whole-recording peak':'this interval’s peak'}`],['spectrum','Frequency spectrum',a.sourceContainer==='M4A'?'Decoded M4A':'Original audio','Hann PSD · up to 64 averaged frames'],['spectrogram','Spectrogram',a.sourceContainer==='M4A'?'Decoded M4A':'Original audio','Frequency content over time · shared color scale'],['envelope','RMS envelope','100 ms blocks','Audio level over time; not breathing rate']]){
      const heading=node('div',undefined,'chart-label');heading.append(node('span',title),node('small',unit));const canvas=node('canvas');canvas.dataset.chart=key==='raw'&&a.sourceContainer==='M4A'?'decoded':key;canvas.dataset.interval=row.id;canvas.setAttribute('aria-label',`${title}, ${row.start_s} to ${row.end_s} seconds`);card.append(heading,canvas,node('p',note,'chart-note'));charts[key]=canvas;
    }
    const d=derived(row),stats=node('div',undefined,'spectral-stats');
    for(const [label,value]of [['RMS',decibel(row.rms_dbfs)+' dBFS'],['Centroid',fmt(d.spectral.spectral_centroid_hz,0)+' Hz'],['95% roll-off',fmt(d.spectral.rolloff_95_hz,0)+' Hz'],['1–4 kHz power',fmt(d.spectral.band_1000_4000_pct,1)+'%']]){const item=node('div',label);item.append(node('strong',value));stats.append(item);}card.append(stats);
    const samples=node('button',a.sourceContainer==='M4A'?'Download decoded + normalized samples CSV':'Download raw + normalized samples CSV','sample-export');samples.onclick=()=>exportSamples(row);card.append(samples);$('comparisonGrid').append(card);
    const relative=points=>points.map(p=>[p[0]-row.start_s,...p.slice(1)]);
    plot(charts.raw,relative(d.waveform),{xmax:timeMax,ymin:-rawRange,ymax:rawRange,color:colors[index],ylabel:a.sourceContainer==='M4A'?'Decoded amplitude / FS':'Raw amplitude / FS'});
    plot(charts.normalized,relative(d.waveform.map(p=>[p[0],p[1]*gain(row),p[2]*gain(row)])),{xmax:timeMax,ymin:-1.05,ymax:1.05,color:colors[index],ylabel:'Normalized amplitude'});
    plot(charts.spectrum,d.spectrum.map(p=>[p.frequency_hz,Math.max(-150,p.db??-150)]),{xmax:a.sampleRate/2,ymin:-150,ymax:0,xlabel:'Frequency / Hz',ylabel:'dB re FS²/Hz',color:colors[index]});
    spectrogram(charts.spectrogram,row);
    plot(charts.envelope,d.envelope.map(p=>[p.time_s-row.start_s,Math.max(-120,p.rms_dbfs??-120)]),{xmax:timeMax,ymin:-120,ymax:Math.max(0,row.peak_dbfs??0),ylabel:'RMS / dBFS',color:colors[index]});
  });
}
async function playInterval(row){const player=$('playback');player.pause();player.currentTime=row.start_s;state.playEnd=row.end_s;try{await player.play();}catch{state.playEnd=null;toast('Playback could not start. Use the original audio player or download the original file to play it in your audio app.',true);}}
$('playback').addEventListener('timeupdate',()=>{if(state.playEnd!==null&&$('playback').currentTime>=state.playEnd){$('playback').pause();state.playEnd=null;}});
$('playback').addEventListener('seeking',()=>{if(state.playEnd!==null&&$('playback').currentTime>state.playEnd)state.playEnd=null;});
function renderSession(){
  const a=state.audio;$('fileInventory').replaceChildren(...state.collection.files.map(f=>{const row=node('div',undefined,'file-row');row.append(node('code',f.path),node('span',bytesLabel(f.size)));return row;}));
  $('eventRows').replaceChildren(...a.events.map(e=>{const tr=node('tr');[e.in_audio?fmt(e.time_s,3):e.time_s!==null?fmt(e.time_s,3)+' (outside)':'Unmapped',e.label||'—',e.mapping_basis].forEach(v=>tr.append(node('td',v)));return tr;}));if(!a.events.length){const tr=node('tr'),td=node('td','No event marks supplied.');td.colSpan=3;tr.append(td);$('eventRows').append(tr);}
  $('metadataView').textContent=JSON.stringify({source_path:a.file.path,source_sha256:a.sha256,source_metadata:a.metadata},null,2);
}
$('exportMetrics').onclick=()=>{if(state.audio)download(C.csv(state.rows.map(r=>({session_id:state.audio.metadata.bundle_id_local??null,...r})),['session_id',...C.METRIC_COLUMNS]),'audio_interval_measurements.csv','text/csv');};
async function exportSamples(row){
  if(state.busy)return;if(row.sample_count>1000000){toast('Sample CSV is limited to one million rows per export. Choose a shorter interval; download the original for the complete recording.',true);return;}
  setBusy(true,'Preparing sample CSV…');await nextPaint();try{
    const a=state.audio,g=gain(row),chunks=[`sample_index,time_s,${a.sourceContainer==='M4A'?'decoded':'raw'}_amplitude_fs,normalized_amplitude,normalization_gain\n`];let block='',count=0;
    for await(const chunk of IO.sampleChunks(a,row.start_sample,row.end_sample_exclusive))for(let j=0;j<chunk.samples.length;j++){const i=chunk.start+j,x=chunk.samples[j];block+=`${i},${i/a.sampleRate},${x},${x*g},${g}\n`;if(++count%10000===0){chunks.push(block);block='';}}
    if(block)chunks.push(block);download(new Blob(chunks,{type:'text/csv'}),`${cleanName(a.file.name)}_${row.id}_samples.csv`);toast('Full-resolution samples exported for this channel and interval.');
  }catch(e){toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}
}
$('downloadOriginal').onclick=()=>{if(!state.audio||state.busy)return;const file=state.audio.file,blob=IO.sourceBlob(file,state.audio.mimeType);if(blob)download(blob,file.name);else toast('The host adapter does not provide a downloadable Blob. Keep the original source file.',true);};
function analysisManifest(){const a=state.audio;return {schema_version:'audiorate-postcapture-0.6',session_id:a.metadata.bundle_id_local??null,created_utc:new Date().toISOString(),source:{path:a.file.path,sha256:a.sha256,original_bytes:a.file.size,sample_rate_hz:a.sourceContainer==='M4A'?a.sourceSampleRate:a.sampleRate,container:a.sourceContainer||'WAV',container_audio_description:a.sourceInfo||null,channels:a.channels,analyzed_channel_one_based:a.channelIndex+1,encoding:a.sourceContainer==='M4A'?a.sourceInfo.codec_tag:a.format===3?'IEEE_FLOAT':'PCM',bit_depth:a.bitDepth,original_audio_modified:false,source_metadata:a.metadata,intake:state.collection.intake||null},analysis:{storage:a.analysisStorage||'whole_file_m4a_preview',wav_read_chunk_bytes:a.reader?524288:null,waveform_bin_seconds:a.reader?0.1:null,whole_wav_sample_array:false,sample_rate_hz:a.sampleRate,decoder:a.decodeInfo||null,sample_origin:a.sourceContainer==='M4A'?'browser_decoded_m4a':'wav_pcm',normalization:state.normalization,formula:'normalized_sample = analysis_sample / selected_peak; zero peak uses gain 1',normalization_peak_definition:state.normalization==='recording'?'max absolute sample of selected channel over entire file':'max absolute sample within each interval',interval_length_s:state.seconds,interval_bounds:'start inclusive, end exclusive; rounded to analysis sample frames',resampling:a.decodeInfo?.resampling||false,detrending:false,psd:'Hann; 1024-point FFT, reduced for short windows; up to 64 evenly spaced periodograms; one-sided FS^2/Hz',spectrogram:'Hann; 512-point FFT, reduced for short windows; up to 200 time columns; one-sided FS^2/Hz; color limits -100 to -20 dB',rms_envelope_block_seconds:.1,near_full_scale_threshold:.999,zero_crossing_rule:'sign changes ignoring exact zeros; count divided by interval duration',zero_power_db_value:'null / blank CSV cell; plots use display floor',physiological_estimation:false},selected_intervals:selectedRows().map(r=>({...r,normalization_gain:gain(r),...derived(r).spectral})),all_intervals:state.rows,warnings:a.warnings,events_time_verification:'Mapping from supplied fields only; physical synchronization not verified'};}
$('exportAnalysis').onclick=async()=>{
  if(!state.audio||state.busy)return;if(!state.selected.length){toast('Choose at least one interval to export a comparison.',true);return;}
  setBusy(true,'Building your analysis ZIP…');await nextPaint();
  try{const a=state.audio,zip=new JSZip(),prefix=cleanName(a.file.name.replace(/\.(wav|m4a)$/i,''))+'_analysis/',manifest=analysisManifest();
    zip.file(prefix+'analysis.json',JSON.stringify(manifest,null,2));zip.file(prefix+'interval_measurements.csv',C.csv(state.rows.map(r=>({session_id:state.audio.metadata.bundle_id_local??null,...r})),['session_id',...C.METRIC_COLUMNS]));
    const spectral=selectedRows().map(r=>({interval:r.id,start_s:r.start_s,end_s:r.end_s,normalization_gain:gain(r),...derived(r).spectral}));zip.file(prefix+'selected_spectral_measurements.csv',C.csv(spectral,Object.keys(spectral[0])));
    if(a.events.length)zip.file(prefix+'mapped_events.csv',C.csv(a.events.map(e=>({session_id:a.metadata.bundle_id_local??null,...e})),['session_id','host_time_ns','label','detail','time_s','mapping_basis','in_audio']));
    for(const row of selectedRows()){const d=derived(row);zip.file(prefix+row.id+'/spectrum.csv',C.csv(d.spectrum,['frequency_hz','psd_fs2_hz','db']));zip.file(prefix+row.id+'/rms_envelope.csv',C.csv(d.envelope,['time_s','rms_fs','rms_dbfs']));}
    for(const canvas of document.querySelectorAll('#comparisonGrid canvas')){if(!canvas.width)continue;const blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/png'));if(!blob)throw Error('A plot could not be exported.');zip.file(prefix+canvas.dataset.interval+'/'+canvas.dataset.chart+'.png',await blob.arrayBuffer());}
    if($('includeOriginal').checked){if(a.file.size>IO.INLINE_LIMIT)throw Error('Download large originals separately to keep the analysis ZIP small.');zip.file(prefix+'original/'+a.file.name,await IO.readBytes(a.file));}
    zip.file(prefix+'README.txt','AudioRate post-capture analysis. Source audio bytes are never rewritten. See analysis.json for sample rate, channel, normalization gain, source hash and methods. Spectra and RMS use unnormalized analysis samples. M4A analysis uses browser-decoded samples; see decoder metadata for rate and timing limitations. Peak normalization is not denoising. Event mapping does not establish physical synchronization. No breathing-rate, HRR or clinical inference is performed. Zero-power dB values appear as null/blank in measurements. Chart-only display floors are not measured noise floors. Plot PNG names identify interval IDs; analysis.json supplies the exact interval times. Imported sensor files are not resampled or analyzed.\n');
    const blob=await zip.generateAsync({type:'blob',compression:'STORE'});download(blob,cleanName(a.file.name.replace(/\.(wav|m4a)$/i,''))+'_analysis.zip','application/zip');toast('Analysis ZIP downloaded. Your original files were not changed.');
  }catch(e){toast(e.message,true);}finally{setBusy(false,'Local analysis · original file preserved');}
};
window.addEventListener('resize',()=>{clearTimeout(resizeTimer);resizeTimer=setTimeout(()=>{renderOverview();renderComparisons();},180);});

// Browser/native integration boundary: completed local files enter through the
// same validated import path as a user-selected file. No remote upload endpoint.
function renderWatch(status){
  $('autoBadge').textContent=status.active?'Watching':'Not watching';
  $('autoStatus').textContent=status.message;
  $('watchFolder').textContent='Folder: '+(status.folder||'—');
  $('watchLastScan').textContent='Last scan: '+(status.lastScan?new Date(status.lastScan).toLocaleTimeString():'—');
  $('watchLastImport').textContent='Last import: '+(status.lastLoaded?status.lastLoaded.label+' · '+new Date(status.lastLoaded.at).toLocaleTimeString():'—');
  $('scanWatch').disabled=!status.active;$('stopWatch').disabled=!status.active;$('watchMode').disabled=status.active;
  $('watchArrivals').replaceChildren(...status.items.map(item=>{const row=node('li'),label=node('span',item.label),stateLabel=node('small',item.status+(item.error?' · '+item.error:''));if(item.status==='Failed')stateLabel.className='failed';row.append(label,stateLabel);return row;}));
}
const autoWatcher=new AudioRateWatch.FolderWatcher({
  canImport:()=>!state.busy&&!document.hidden,
  onUpdate:renderWatch,
  onCandidate:(candidate,shouldCommit)=>loadFiles(candidate.files,{origin:'watch',shouldCommit,preferredAudioPath:candidate.preferredAudioPath,expectedFiles:candidate.expectedFiles,handoff:candidate.manifest?{schema_version:candidate.manifest.schema_version,session_id:candidate.manifest.session_id,marker_path:candidate.markerPath,payload_hashes_verified:true}:{completion:'size_and_mtime_stability_only'}})
});
$('chooseWatch').onclick=async()=>{
  if(typeof window.showDirectoryPicker!=='function'||globalThis.isSecureContext===false){toast('Folder watching needs a supported desktop browser and a secure context. Use desktop Chrome/Edge and, if needed, the source package’s local launcher. Manual file import still works.',true);return;}
  $('chooseWatch').disabled=true;
  try{const handle=await window.showDirectoryPicker({id:'audiorate-inbox',mode:'read'});await autoWatcher.start(handle,$('watchMode').value);}
  catch(e){if(e.name!=='AbortError')toast('Could not connect the folder: '+e.message,true);}
  finally{$('chooseWatch').disabled=false;}
};
$('stopWatch').onclick=()=>autoWatcher.stop('Auto-import stopped. The current analysis stays open.');
$('scanWatch').onclick=()=>autoWatcher.scanNow({retry:true});
$('watchMode').onchange=()=>{$('watchHelp').textContent=$('watchMode').value==='completed'?'Completed-session mode checks the ready marker, file sizes and hashes before loading. The newest arrival replaces the current view.':'Quick-test mode waits for an unchanged size and modification time for at least 3 seconds. This does not prove a recording has stopped; use completed-session mode with the app.';};
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&autoWatcher.active)autoWatcher.scanNow();});
window.addEventListener('pagehide',()=>autoWatcher.stop('Page closed or suspended. Reconnect the folder to resume.'));
window.AudioRateDashboard=Object.freeze({
  version:'0.6.0',
  importFiles:(files,options={})=>loadFiles(files,{origin:'integration',preferredAudioPath:options.preferredAudioPath}),
  stopWatching:()=>autoWatcher.stop('Auto-import stopped by the host app.'),
  getStatus:()=>({busy:state.busy,watching:autoWatcher.active,loaded_file:state.audio?.file.path||null})
});
renderWatch({active:false,folder:null,lastScan:null,lastLoaded:null,message:'Choose a dedicated folder on this computer. Access is read-only.',items:[]});
if(typeof window.showDirectoryPicker!=='function')$('watchSupport').textContent='This browser does not expose folder watching. Use desktop Chrome/Edge for auto-import, or keep using manual file/ZIP import. The source package includes a localhost launcher.';
