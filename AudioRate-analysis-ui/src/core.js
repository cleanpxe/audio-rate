/* Post-capture audio analysis. No microphone or sensor acquisition. */
(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.AudioRateCore=api;})(typeof globalThis!=='undefined'?globalThis:this,function(){
'use strict';
function parseWav(buffer,channelIndex=0){const v=new DataView(buffer),text=(o,n)=>String.fromCharCode(...new Uint8Array(buffer,o,n));if(v.byteLength<12||text(0,4)!=='RIFF'||text(8,4)!=='WAVE')throw Error('Expected a little-endian RIFF WAV.');let f,d;
 for(let p=12;p+8<=v.byteLength;){const id=text(p,4),len=v.getUint32(p+4,true),a=p+8;if(a+len>v.byteLength)throw Error('Truncated WAV chunk.');if(id==='fmt '){if(len<16)throw Error('Invalid WAV format.');let code=v.getUint16(a,true);if(code===65534&&len>=40)code=v.getUint16(a+24,true);f={format:code,channels:v.getUint16(a+2,true),sampleRate:v.getUint32(a+4,true),align:v.getUint16(a+12,true),bitDepth:v.getUint16(a+14,true)}}if(id==='data')d={start:a,bytes:len};p=a+len+(len%2)}
 if(!f||!d||![1,3].includes(f.format)||!f.sampleRate||!f.channels||f.align!==f.channels*f.bitDepth/8||d.bytes%f.align)throw Error('Unsupported or malformed PCM WAV.');
 if(f.format===1&&![8,16,24,32].includes(f.bitDepth)||f.format===3&&![32,64].includes(f.bitDepth))throw Error('Unsupported WAV bit depth.');
 const frames=d.bytes/f.align;if(frames<8)throw Error('At least eight samples are required.');if(frames>24000000)throw Error('The in-memory reference parser is limited to 24 million frames; use the streaming WAV reader for sessions.');if(!Number.isInteger(channelIndex)||channelIndex<0||channelIndex>=f.channels)throw Error('Invalid channel.');const samples=new Float64Array(frames);
 for(let i=0;i<frames;i++){const p=d.start+i*f.align+channelIndex*f.bitDepth/8;let x;if(f.format===3)x=f.bitDepth===32?v.getFloat32(p,true):v.getFloat64(p,true);else if(f.bitDepth===8)x=(v.getUint8(p)-128)/128;else if(f.bitDepth===16)x=v.getInt16(p,true)/32768;else if(f.bitDepth===24){let n=v.getUint8(p)|(v.getUint8(p+1)<<8)|(v.getUint8(p+2)<<16);if(n&0x800000)n-=0x1000000;x=n/8388608}else x=v.getInt32(p,true)/2147483648;if(!Number.isFinite(x))throw Error('WAV contains non-finite samples.');samples[i]=x;}
 return {...f,channelIndex,frames,samples,duration:frames/f.sampleRate,nativeRatePass:[16000,44100,48000].includes(f.sampleRate),scaffoldFormatPass:f.format===1&&f.bitDepth===16&&f.channels===1&&[16000,48000].includes(f.sampleRate)};
}
function csv(rows,columns){const cell=v=>{let s=v==null?'':String(v);return /[",\n\r]/.test(s)?'"'+s.replace(/"/g,'""')+'"':s};return columns.map(cell).join(',')+'\n'+rows.map(r=>columns.map(k=>cell(r[k])).join(',')).join('\n')+'\n';}
function parseCSV(text,maxRows=Infinity){const table=[];let row=[],cell='',quoted=false;for(let i=0;i<text.length;i++){const ch=text[i];if(quoted){if(ch==='"'&&text[i+1]==='"'){cell+='"';i++}else if(ch==='"')quoted=false;else cell+=ch;}else if(ch==='"'){if(cell.length)throw Error('Malformed CSV quote.');quoted=true;}else if(ch===','){row.push(cell);cell='';}else if(ch==='\n'){row.push(cell.replace(/\r$/,''));if(row.some(x=>x!==''))table.push(row);if(table.length>maxRows+1)throw Error('CSV exceeds the row limit.');row=[];cell='';}else cell+=ch;}if(quoted)throw Error('Unclosed CSV quote.');if(cell.length||row.length){row.push(cell.replace(/\r$/,''));table.push(row)}if(!table.length)return[];if(table.length>maxRows+1)throw Error('CSV exceeds the row limit.');const head=table.shift();return table.map(r=>{if(r.length!==head.length)throw Error('CSV row width differs from header.');return Object.fromEntries(head.map((k,i)=>[k,r[i]]))});}
function fftPower(samples,start,n,end=samples.length){const re=new Float64Array(n),im=new Float64Array(n);let energy=0;for(let i=0;i<n;i++){const w=.5-.5*Math.cos(2*Math.PI*i/n);re[i]=(start+i<end?(samples[start+i]||0):0)*w;energy+=w*w;}for(let i=1,j=0;i<n;i++){let bit=n>>1;for(;j&bit;bit>>=1)j^=bit;j^=bit;if(i<j){const tmp=re[i];re[i]=re[j];re[j]=tmp}}for(let len=2;len<=n;len<<=1){const angle=-2*Math.PI/len;for(let i=0;i<n;i+=len){for(let k=0;k<len/2;k++){const c=Math.cos(angle*k),s=Math.sin(angle*k),j=i+k+len/2,tr=re[j]*c-im[j]*s,ti=re[j]*s+im[j]*c;re[j]=re[i+k]-tr;im[j]=im[i+k]-ti;re[i+k]+=tr;im[i+k]+=ti}}}return {power:Array.from(re.slice(0,n/2+1),(r,i)=>r*r+im[i]*im[i]),energy};}
function spectrum(samples,rate,start=0,end=samples.length){const count=end-start;let n=1024;while(n>count&&n>8)n>>=1;const windows=Math.max(1,Math.min(64,Math.floor(count/n)));const p=new Float64Array(n/2+1);for(let w=0;w<windows;w++){const offset=start+(windows===1?0:Math.round((count-n)*w/(windows-1)));const result=fftPower(samples,offset,n,end);for(let k=0;k<p.length;k++)p[k]+=result.power[k]/(rate*result.energy)*(k===0||k===n/2?1:2)/windows;}return Array.from(p,(v,k)=>({frequency_hz:k*rate/n,psd_fs2_hz:v,db:v>0?10*Math.log10(v):null}));}

function inspectZip(buffer,limit=128*1024*1024){const v=new DataView(buffer);let end=-1;for(let p=v.byteLength-22;p>=Math.max(0,v.byteLength-65557);p--){if(v.getUint32(p,true)===0x06054b50&&p+22+v.getUint16(p+20,true)===v.byteLength){end=p;break;}}if(end<0)throw Error('ZIP directory was not found.');const count=v.getUint16(end+10,true),size=v.getUint32(end+12,true),offset=v.getUint32(end+16,true);if(v.getUint16(end+4,true)||v.getUint16(end+6,true)||v.getUint16(end+8,true)!==count||count>64||offset+size!==end)throw Error('Use a small, single-session ZIP (no multipart or ZIP64 archives).');let p=offset,total=0;for(let i=0;i<count;i++){if(p+46>end||v.getUint32(p,true)!==0x02014b50)throw Error('Invalid ZIP directory.');const flags=v.getUint16(p+8,true),method=v.getUint16(p+10,true),expanded=v.getUint32(p+24,true);if(flags&1||![0,8].includes(method))throw Error('Encrypted or unsupported ZIP compression.');total+=expanded;if(total>limit)throw Error('Expanded bundle exceeds the 128 MB review limit.');p+=46+v.getUint16(p+28,true)+v.getUint16(p+30,true)+v.getUint16(p+32,true);if(p>end)throw Error('Truncated ZIP directory.');}if(p!==end)throw Error('ZIP directory length mismatch.');return {entries:count,expandedBytes:total};}

const db = amplitude => amplitude > 0 ? 20 * Math.log10(amplitude) : null;
function measure(samples,rate,start,end) {
  if(!Number.isFinite(rate)||rate<=0||!Number.isInteger(start)||!Number.isInteger(end)||start<0||end>samples.length||end<=start)throw Error('Invalid audio interval.');
  let sum=0,square=0,peak=0,zeros=0,near=0,crossings=0,lastSign=0;
  for(let i=start;i<end;i++) {
    const x=samples[i],a=Math.abs(x);sum+=x;square+=x*x;peak=Math.max(peak,a);
    if(x===0)zeros++;if(a>=.999)near++;
    const sign=Math.sign(x);if(sign&&lastSign&&sign!==lastSign)crossings++;if(sign)lastSign=sign;
  }
  const count=end-start,rms=Math.sqrt(square/count),duration=count/rate;
  return {start_sample:start,end_sample_exclusive:end,start_s:start/rate,end_s:end/rate,duration_s:duration,sample_count:count,rms_fs:rms,rms_dbfs:db(rms),peak_fs:peak,peak_dbfs:db(peak),dc_offset_fs:sum/count,exact_zero_pct:zeros/count*100,near_full_scale_pct:near/count*100,zero_crossings_per_s:crossings/duration,crest_factor_db:rms?20*Math.log10(peak/rms):null,flags:[near?'near_full_scale':'',!rms?'digital_silence':''].filter(Boolean).join(';')};
}
function intervals(samples,rate,seconds=10) {
  if(!Number.isFinite(seconds)||seconds<.1||seconds>600)throw Error('Interval length must be between 0.1 and 600 seconds.');
  const size=Math.max(1,Math.round(seconds*rate)),rows=[];
  if(Math.ceil(samples.length/size)>2000)throw Error('Too many intervals. Increase the interval length (maximum 2,000 rows).');
  for(let start=0;start<samples.length;start+=size){const end=Math.min(samples.length,start+size),row=measure(samples,rate,start,end);row.id='window_'+rows.length;row.kind='regular';if(end-start<size)row.flags=[row.flags,'partial_window'].filter(Boolean).join(';');rows.push(row);}
  return rows;
}
function customInterval(samples,rate,startSeconds,endSeconds,id) {
  if(!Number.isFinite(startSeconds)||!Number.isFinite(endSeconds)||startSeconds<0||endSeconds>samples.length/rate||endSeconds<=startSeconds)throw Error('Choose a start and end inside the recording, with end after start.');
  const start=Math.round(startSeconds*rate),end=Math.min(samples.length,Math.round(endSeconds*rate));
  return {...measure(samples,rate,start,end),id,kind:'custom'};
}
function normalizationGain(mode,filePeak,intervalPeak){if(!['recording','interval'].includes(mode))throw Error('Unknown normalization method.');const peak=mode==='recording'?filePeak:intervalPeak;return peak>0?1/peak:1;}
function rmsEnvelope(samples,rate,start,end,blockSeconds=.1){const size=Math.max(1,Math.round(rate*blockSeconds)),rows=[];for(let i=start;i<end;i+=size){const stop=Math.min(end,i+size);let sum=0;for(let j=i;j<stop;j++)sum+=samples[j]*samples[j];const rms=Math.sqrt(sum/(stop-i));rows.push({time_s:(i+stop)/2/rate,rms_fs:rms,rms_dbfs:db(rms)});}return rows;}
function spectralMeasures(spectrum,rate){
  const total=spectrum.reduce((s,r)=>s+r.psd_fs2_hz,0),width=spectrum.length>1?spectrum[1].frequency_hz:0;
  if(!total)return {spectral_centroid_hz:null,rolloff_95_hz:null,spectral_power_fs2:0,band_0_200_pct:null,band_200_1000_pct:null,band_1000_4000_pct:null,band_4000_nyquist_pct:null};
  let cumulative=0,rolloff=null,weighted=0;const bands=[0,0,0,0];
  for(const r of spectrum){const f=r.frequency_hz,p=r.psd_fs2_hz;weighted+=f*p;cumulative+=p;if(rolloff===null&&cumulative>=.95*total)rolloff=f;bands[f<200?0:f<1000?1:f<4000?2:3]+=p;}
  return {spectral_centroid_hz:weighted/total,rolloff_95_hz:rolloff,spectral_power_fs2:total*width,band_0_200_pct:bands[0]/total*100,band_200_1000_pct:bands[1]/total*100,band_1000_4000_pct:bands[2]/total*100,band_4000_nyquist_pct:rate/2>=4000?bands[3]/total*100:null};
}
function mapEvents(rows,metadata,audioName,rate,frames){
  if(!rows.length)return [];
  const exactInteger=value=>{
    if(typeof value==='number')return Number.isSafeInteger(value)&&value>=0?BigInt(value):null;
    if(typeof value==='string'&&/^\d+$/.test(value)){const n=BigInt(value);return n<=18446744073709551615n?n:null;}
    return null;
  };
  const anchor=metadata?.audio_anchor,host=exactInteger(anchor?.host_time_ns);
  if(host===null||!Number.isFinite(anchor?.sample_rate)||anchor.sample_rate!==rate)
    throw Error('Event mapping requires audio_anchor.host_time_ns and audio_anchor.sample_rate matching the WAV.');
  if(metadata?.audio?.file&&String(metadata.audio.file).split('/').at(-1)!==audioName)
    throw Error('Event metadata audio.file does not match the selected recording.');
  return rows.map(r=>{
    const event=exactInteger(r.host_time_ns);
    if(event===null)throw Error('Event rows require an exact uint64 host_time_ns (nanoseconds).');
    // WAV sample zero is the anchor. sample_time is an engine position, not a file offset.
    const delta=event-host,t=Number(delta/1000000000n)+Number(delta%1000000000n)/1e9;
    return {...r,time_s:t,mapping_basis:'audio_anchor_host_time_ns',in_audio:t>=0&&t<frames/rate};
  });
}
// Preserve large integer tokens (including host_time_ns) before JSON.parse can
// round them. JSON strings are copied verbatim, including escapes and digits.
function parseMetadataJSON(text){
  let output='';
  for(let i=0;i<text.length;){
    if(text[i]==='"'){const start=i++;while(i<text.length){if(text[i]==='\\'){i+=2;continue;}if(text[i++]==='"')break;}output+=text.slice(start,i);}
    else if(text[i]==='-'||/\d/.test(text[i])){const start=i++;while(i<text.length&&/[\d.eE+-]/.test(text[i]))i++;const token=text.slice(start,i);output+=/^-?\d+$/.test(token)&&!Number.isSafeInteger(Number(token))?JSON.stringify(token):token;}
    else output+=text[i++];
  }
  return JSON.parse(output);
}
function waveEnvelope(samples,rate,start,end,bins=900,gain=1){const points=[],count=end-start,n=Math.min(bins,count);for(let b=0;b<n;b++){const lo=start+Math.floor(b*count/n),hi=start+Math.floor((b+1)*count/n);let min=Infinity,max=-Infinity;for(let i=lo;i<hi;i++){min=Math.min(min,samples[i]);max=Math.max(max,samples[i]);}points.push([(lo+hi-1)/2/rate,min*gain,max*gain]);}return points;}
const METRIC_COLUMNS=['id','kind','start_sample','end_sample_exclusive','start_s','end_s','duration_s','sample_count','rms_fs','rms_dbfs','peak_fs','peak_dbfs','dc_offset_fs','exact_zero_pct','near_full_scale_pct','zero_crossings_per_s','crest_factor_db','flags'];
return {parseWav,csv,parseCSV,parseMetadataJSON,fftPower,spectrum,inspectZip,measure,intervals,customInterval,normalizationGain,rmsEnvelope,spectralMeasures,mapEvents,waveEnvelope,METRIC_COLUMNS};
});
