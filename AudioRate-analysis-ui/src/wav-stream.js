/* Bounded WAV reads. The recording is never expanded into a full sample array. */
(function(root,factory){if(typeof module==='object'&&module.exports)module.exports=factory(require('./core.js'));else root.AudioRateWavStream=factory(root.AudioRateCore);})(globalThis,function(C){
'use strict';
const CHUNK_BYTES=512*1024,MAX_WAV_BYTES=0xffffffff+8,MAX_SUMMARY_BINS=216000;
const db=x=>x>0?20*Math.log10(x):null;
const empty=()=>({count:0,sum:0,square:0,min:Infinity,max:-Infinity,zeros:0,near:0,crossings:0,firstSign:0,lastSign:0});
function add(a,x){
  a.count++;a.sum+=x;a.square+=x*x;if(x<a.min)a.min=x;if(x>a.max)a.max=x;
  if(x===0)a.zeros++;if(Math.abs(x)>=.999)a.near++;
  const sign=Math.sign(x);if(sign){if(!a.firstSign)a.firstSign=sign;if(a.lastSign&&sign!==a.lastSign)a.crossings++;a.lastSign=sign;}
}
function merge(a,b){
  if(!b.count)return a;
  a.count+=b.count;a.sum+=b.sum;a.square+=b.square;a.min=Math.min(a.min,b.min);a.max=Math.max(a.max,b.max);a.zeros+=b.zeros;a.near+=b.near;
  a.crossings+=b.crossings+(a.lastSign&&b.firstSign&&a.lastSign!==b.firstSign?1:0);
  if(!a.firstSign)a.firstSign=b.firstSign;if(b.lastSign)a.lastSign=b.lastSign;return a;
}
function metric(a,rate,start,end){
  const count=end-start,rms=Math.sqrt(a.square/count),peak=Math.max(Math.abs(a.min),Math.abs(a.max)),duration=count/rate;
  return {start_sample:start,end_sample_exclusive:end,start_s:start/rate,end_s:end/rate,duration_s:duration,sample_count:count,rms_fs:rms,rms_dbfs:db(rms),peak_fs:peak,peak_dbfs:db(peak),dc_offset_fs:a.sum/count,exact_zero_pct:a.zeros/count*100,near_full_scale_pct:a.near/count*100,zero_crossings_per_s:a.crossings/duration,crest_factor_db:rms?20*Math.log10(peak/rms):null,flags:[a.near?'near_full_scale':'',!rms?'digital_silence':''].filter(Boolean).join(';')};
}
function decoder(v,info,channel){const step=info.bitDepth/8,offset=channel*step;return i=>{
  const p=i*info.align+offset;let x;
  if(info.format===3)x=step===4?v.getFloat32(p,true):v.getFloat64(p,true);
  else if(step===1)x=(v.getUint8(p)-128)/128;
  else if(step===2)x=v.getInt16(p,true)/32768;
  else if(step===3){let n=v.getUint8(p)|(v.getUint8(p+1)<<8)|(v.getUint8(p+2)<<16);if(n&0x800000)n-=0x1000000;x=n/8388608;}
  else x=v.getInt32(p,true)/2147483648;
  if(!Number.isFinite(x))throw Error('WAV contains non-finite samples.');return x;
};}
async function parseHeader(file,read){
  if(file.size<12||file.size>MAX_WAV_BYTES)throw Error('Expected a RIFF WAV no larger than its 4 GiB format limit.');
  const head=await read(file,0,12),h=new DataView(head.buffer,head.byteOffset,head.byteLength),tag=(b,p)=>String.fromCharCode(...b.subarray(p,p+4));
  if(tag(head,0)!=='RIFF'||tag(head,8)!=='WAVE')throw Error('Expected a little-endian RIFF WAV. RF64 is not supported.');
  const riffEnd=h.getUint32(4,true)+8;if(riffEnd<12||riffEnd!==file.size)throw Error('WAV RIFF size differs from the completed file size.');
  let info,data;let chunks=0;
  for(let p=12;p<riffEnd;){
    if(++chunks>10000||p+8>riffEnd)throw Error('Invalid WAV chunk table.');
    const b=await read(file,p,p+8),v=new DataView(b.buffer,b.byteOffset,b.byteLength),id=tag(b,0),length=v.getUint32(4,true),start=p+8,end=start+length;
    if(end>riffEnd)throw Error('Truncated WAV chunk.');
    if(id==='fmt '){
      if(info||length<16)throw Error('Invalid or duplicate WAV format.');
      const f=await read(file,start,start+Math.min(length,40)),w=new DataView(f.buffer,f.byteOffset,f.byteLength);let format=w.getUint16(0,true);
      if(format===65534){if(length<40||w.getUint16(16,true)<22)throw Error('Invalid extensible WAV format.');format=w.getUint16(24,true);const guid=Array.from(f.subarray(26,40));if(guid.join(',')!=='0,0,0,0,16,0,128,0,0,170,0,56,155,113')throw Error('Unsupported WAV subformat GUID.');if(w.getUint16(18,true)!==w.getUint16(14,true))throw Error('Packed WAV valid-bit counts are not supported.');}
      info={format,channels:w.getUint16(2,true),sampleRate:w.getUint32(4,true),byteRate:w.getUint32(8,true),align:w.getUint16(12,true),bitDepth:w.getUint16(14,true)};
    }
    if(id==='data'){if(data)throw Error('Multiple WAV data chunks are not supported.');data={dataStart:start,dataBytes:length};}
    p=end+(length%2);if(p>riffEnd)throw Error('Missing WAV chunk padding.');
  }
  if(!info||!data||![1,3].includes(info.format)||!info.channels||info.channels>8||info.sampleRate<1||info.sampleRate>384000||info.align!==info.channels*info.bitDepth/8||info.byteRate!==info.sampleRate*info.align||data.dataBytes%info.align)throw Error('Unsupported or malformed PCM WAV.');
  if(info.format===1&&![8,16,24,32].includes(info.bitDepth)||info.format===3&&![32,64].includes(info.bitDepth))throw Error('Unsupported WAV bit depth.');
  const frames=data.dataBytes/info.align;if(frames<8)throw Error('At least eight samples are required.');
  if(Math.ceil(frames/Math.max(1,Math.round(info.sampleRate*.1)))>MAX_SUMMARY_BINS)throw Error('This review supports up to six hours of 100 ms summaries per WAV.');
  return {...info,...data,frames,duration:frames/info.sampleRate,nativeRatePass:[16000,44100,48000].includes(info.sampleRate),scaffoldFormatPass:[16000,44100,48000].includes(info.sampleRate)&&info.format===1&&info.bitDepth===16&&info.channels===1};
}
class Reader {
  constructor(file,info,read,channel=0){if(!Number.isInteger(channel)||channel<0||channel>=info.channels)throw Error('Invalid channel.');Object.assign(this,info);this.file=file;this.read=read;this.channelIndex=channel;this.blockFrames=Math.max(1,Math.round(info.sampleRate*.1));this.blocks=null;}
  checkRange(start,end){if(!Number.isInteger(start)||!Number.isInteger(end)||start<0||end>this.frames||start>=end)throw Error('Invalid audio interval.');}
  async *samples(start=0,end=this.frames,check=()=>{}){
    this.checkRange(start,end);const step=Math.max(1,Math.floor(CHUNK_BYTES/this.align));
    let chunks=0;for(let at=start;at<end;at+=step){check();const stop=Math.min(end,at+step),b=await this.read(this.file,this.dataStart+at*this.align,this.dataStart+stop*this.align);check();const get=decoder(new DataView(b.buffer,b.byteOffset,b.byteLength),this,this.channelIndex),samples=new Float64Array(stop-at);for(let i=0;i<samples.length;i++)samples[i]=get(i);yield {start:at,samples};if(++chunks%8===0)await new Promise(resolve=>globalThis.setTimeout(resolve,0));}
  }
  async smallSamples(start,end){if(end-start>Math.floor(CHUNK_BYTES/this.align))throw Error('Sample request exceeds the bounded read size.');for await(const chunk of this.samples(start,end))return chunk.samples;}
  async summarize({check=()=>{},progress=()=>{}}={}){
    const blocks=[];let a=empty(),start=0;
    // Decode directly into accumulators: no temporary full-precision sample array
    // for each block during the full-session pass.
    const step=Math.max(1,Math.floor(CHUNK_BYTES/this.align));let chunks=0;
    for(let at=0;at<this.frames;at+=step){
      check();const stop=Math.min(this.frames,at+step);
      const bytes=await this.read(this.file,this.dataStart+at*this.align,this.dataStart+stop*this.align);
      check();const get=decoder(new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength),this,this.channelIndex);
      for(let i=0;i<stop-at;i++){add(a,get(i));if(a.count===this.blockFrames){blocks.push({...a,start,end:start+a.count});start+=a.count;a=empty();}}
      progress(stop/this.frames);
      if(++chunks%8===0)await new Promise(resolve=>globalThis.setTimeout(resolve,0));
    }
    if(a.count)blocks.push({...a,start,end:start+a.count});this.blocks=blocks;return blocks;
  }
  async rangeStats(start,end){
    this.checkRange(start,end);if(!this.blocks)throw Error('Analyze the WAV before requesting intervals.');const a=empty();
    for(let i=Math.floor(start/this.blockFrames);i<this.blocks.length&&this.blocks[i].start<end;i++){
      const b=this.blocks[i],lo=Math.max(start,b.start),hi=Math.min(end,b.end);
      if(lo===b.start&&hi===b.end)merge(a,b);else for await(const chunk of this.samples(lo,hi))for(const x of chunk.samples)add(a,x);
    }
    return a;
  }
  async intervals(seconds=10){
    if(!Number.isFinite(seconds)||seconds<.1||seconds>600)throw Error('Interval length must be between 0.1 and 600 seconds.');
    const size=Math.max(1,Math.round(seconds*this.sampleRate)),rows=[];
    if(Math.ceil(this.frames/size)>2000)throw Error('Too many intervals. Increase the interval length (maximum 2,000 rows).');
    for(let start=0;start<this.frames;start+=size){const end=Math.min(this.frames,start+size),row=metric(await this.rangeStats(start,end),this.sampleRate,start,end);row.id='window_'+rows.length;row.kind='regular';if(end-start<size)row.flags=[row.flags,'partial_window'].filter(Boolean).join(';');rows.push(row);}
    return rows;
  }
  async custom(startSeconds,endSeconds,id){
    if(!Number.isFinite(startSeconds)||!Number.isFinite(endSeconds)||startSeconds<0||endSeconds>this.duration||endSeconds<=startSeconds)throw Error('Choose a start and end inside the recording, with end after start.');
    const start=Math.round(startSeconds*this.sampleRate),end=Math.min(this.frames,Math.round(endSeconds*this.sampleRate));
    return {...metric(await this.rangeStats(start,end),this.sampleRate,start,end),id,kind:'custom'};
  }
  overview(maxBins=1600){
    const blocks=this.blocks,points=[],count=Math.min(maxBins,blocks.length);
    for(let i=0;i<count;i++){const lo=Math.floor(i*blocks.length/count),hi=Math.floor((i+1)*blocks.length/count);let min=Infinity,max=-Infinity;for(let j=lo;j<hi;j++){min=Math.min(min,blocks[j].min);max=Math.max(max,blocks[j].max);}points.push([(blocks[lo].start+blocks[hi-1].end-1)/2/this.sampleRate,min,max]);}return points;
  }
  async detail(row){
    const start=row.start_sample,end=row.end_sample_exclusive,rate=this.sampleRate,count=end-start,envelope=[],waveform=[];
    // Always at most 900 waveform columns. RMS is one value per 0.1 s.
    const first=Math.floor(start/this.blockFrames),last=Math.ceil(end/this.blockFrames),groups=Math.min(900,last-first);
    for(let i=0;i<groups;i++){const lo=Math.max(start,(first+Math.floor(i*(last-first)/groups))*this.blockFrames),hi=Math.min(end,(first+Math.floor((i+1)*(last-first)/groups))*this.blockFrames),a=await this.rangeStats(lo,hi);waveform.push([(lo+hi-1)/2/rate,a.min,a.max]);}
    for(let at=start;at<end;at+=this.blockFrames){const stop=Math.min(end,at+this.blockFrames),a=await this.rangeStats(at,stop),rms=Math.sqrt(a.square/a.count);envelope.push({time_s:(at+stop)/2/rate,rms_fs:rms,rms_dbfs:db(rms)});}
    let n=1024;while(n>count&&n>8)n>>=1;const windows=Math.max(1,Math.min(64,Math.floor(count/n))),power=new Float64Array(n/2+1);
    for(let i=0;i<windows;i++){const at=start+(windows===1?0:Math.round((count-n)*i/(windows-1))),samples=await this.smallSamples(at,Math.min(end,at+n)),p=C.fftPower(samples,0,n,samples.length);for(let k=0;k<power.length;k++)power[k]+=p.power[k]/(rate*p.energy)*(k===0||k===n/2?1:2)/windows;}
    const spectrum=Array.from(power,(p,k)=>({frequency_hz:k*rate/n,psd_fs2_hz:p,db:p>0?10*Math.log10(p):null}));
    let fft=512;while(fft>count&&fft>8)fft>>=1;const columns=[],cols=Math.min(200,Math.max(1,Math.floor(count/128)));
    for(let i=0;i<cols;i++){const at=start+Math.floor(Math.max(0,count-fft)*i/Math.max(1,cols-1)),samples=await this.smallSamples(at,Math.min(end,at+fft)),p=C.fftPower(samples,0,fft,samples.length);columns.push({time_s:(at+fft/2)/rate,power_fs2_hz:Float64Array.from(p.power,(v,k)=>v/(rate*p.energy)*(k===0||k===fft/2?1:2))});}
    return {waveform,envelope,spectrum,spectral:C.spectralMeasures(spectrum,rate),spectrogram:{fft_size:fft,columns}};
  }
}
return {Reader,parseHeader,CHUNK_BYTES,MAX_WAV_BYTES,MAX_SUMMARY_BINS};
});
