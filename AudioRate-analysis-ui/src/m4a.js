/* Read basic MP4 audio metadata, then delegate codec decoding to Web Audio.
   Source bytes are never transferred to a decoder or overwritten. */
(function(root,factory){if(typeof module==='object'&&module.exports)module.exports=factory();else root.AudioRateM4A=factory();})(globalThis,function(){
'use strict';
const MAX_FRAMES=24000000;
function inspect(buffer){
  const v=new DataView(buffer),tag=p=>String.fromCharCode(...new Uint8Array(buffer,p,4));let boxCount=0;
  function boxes(start,end){const result=[];let p=start;while(p+8<=end){if(++boxCount>10000)throw Error('Too many M4A metadata boxes.');let size=v.getUint32(p),header=8;const type=tag(p+4);if(size===1){if(p+16>end)throw Error('Truncated M4A box.');const large=v.getBigUint64(p+8);if(large>BigInt(Number.MAX_SAFE_INTEGER))throw Error('M4A box is too large.');size=Number(large);header=16;}else if(size===0)size=end-p;if(size<header||p+size>end)throw Error('Malformed or truncated M4A box.');result.push({type,start:p,data:p+header,end:p+size});p+=size;}if(p!==end)throw Error('Incomplete M4A metadata.');return result;}
  const children=box=>boxes(box.data,box.end),child=(box,type)=>children(box).find(b=>b.type===type);
  const top=boxes(0,v.byteLength),moov=top.find(b=>b.type==='moov');
  if(!moov)throw Error('This M4A has no readable movie metadata.');
  const tracks=[];
  for(const trak of children(moov).filter(b=>b.type==='trak')){const mdia=child(trak,'mdia');if(!mdia)continue;const hdlr=child(mdia,'hdlr');if(hdlr&&hdlr.data+12<=hdlr.end&&tag(hdlr.data+8)==='soun')tracks.push(mdia);}
  if(tracks.length!==1)throw Error('Use a flattened M4A with one audio track.');
  const mdia=tracks[0],minf=child(mdia,'minf'),stbl=minf&&child(minf,'stbl'),stsd=stbl&&child(stbl,'stsd');
  if(!stsd||stsd.data+8>stsd.end||v.getUint32(stsd.data+4)!==1)throw Error('M4A audio sample description is missing or changes within the file.');
  const entries=boxes(stsd.data+8,stsd.end),entry=entries[0];
  if(entries.length!==1||entry.data+28>entry.end)throw Error('Invalid M4A audio sample entry.');
  if(entry.type==='enca')throw Error('Encrypted M4A is not supported.');
  const version=v.getUint16(entry.data+8);let rate=null,channels=v.getUint16(entry.data+16);
  if(version===0||version===1)rate=v.getUint32(entry.data+24)/65536;
  else if(version===2&&entry.data+44<=entry.end){rate=v.getFloat64(entry.data+32);channels=v.getUint32(entry.data+40);}
  if(!Number.isFinite(rate)||rate<8000||rate>192000||!Number.isInteger(rate))rate=null;
  const mdhd=child(mdia,'mdhd');let duration=null;
  if(mdhd){const p=mdhd.data,version=v.getUint8(p);if(version===0&&p+20<=mdhd.end){const scale=v.getUint32(p+12),ticks=v.getUint32(p+16);if(scale&&ticks!==0xffffffff)duration=ticks/scale;}else if(version===1&&p+32<=mdhd.end){const scale=v.getUint32(p+20),ticks=v.getBigUint64(p+24);if(scale&&ticks<=BigInt(Number.MAX_SAFE_INTEGER))duration=Number(ticks)/scale;}}
  return {container:'M4A',codec_tag:entry.type,codec_label:entry.type==='alac'?'Apple Lossless (ALAC)':entry.type==='mp4a'?'MPEG-4 audio (commonly AAC)':entry.type,compression:entry.type==='alac'?'lossless':'not_verified; may be lossy',reported_sample_rate_hz:rate,reported_channels:channels,media_duration_s:duration,rate_source:rate?'MP4 audio sample description':'unknown'};
}
async function decode(bytes,channel=0,Context=globalThis.OfflineAudioContext||globalThis.webkitOfflineAudioContext){
  const original=bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.length),info=inspect(original);
  if(!Context)throw Error('This browser has no offline audio decoder. Open the HTML in a browser with Web Audio support, or export a PCM WAV.');
  const target=info.reported_sample_rate_hz||48000;
  if(info.media_duration_s!==null&&info.media_duration_s*target>MAX_FRAMES)throw Error('M4A expands beyond 24 million audio frames. Export a shorter recording for browser analysis.');
  if(info.reported_channels>8)throw Error('M4A files with more than eight channels are not supported.');
  let context,decoded;
  try{context=new Context(1,1,target);decoded=await context.decodeAudioData(original.slice(0));}
  catch{throw Error('The browser could not decode this M4A codec. Try another current browser, or export it as PCM WAV without further lossy compression. The original file was not changed.');}
  if(!decoded||!Number.isFinite(decoded.sampleRate)||decoded.sampleRate<=0||decoded.length<8||decoded.length>MAX_FRAMES)throw Error('Decoded audio is empty or exceeds the 24-million-frame limit.');
  if(decoded.numberOfChannels>8||!Number.isInteger(channel)||channel<0||channel>=decoded.numberOfChannels)throw Error('Invalid decoded audio channel.');
  const samples=Float64Array.from(decoded.getChannelData(channel));if(samples.length!==decoded.length||samples.some(x=>!Number.isFinite(x)))throw Error('Decoder returned invalid samples.');
  const resampling=info.reported_sample_rate_hz===null?'unknown':decoded.sampleRate===info.reported_sample_rate_hz?'not_requested_at_container_rate':'decoded_rate_differs_from_container';
  return {format:'browser_decoded',sourceContainer:'M4A',mimeType:'audio/mp4',bitDepth:null,decodedBitDepth:32,sampleRate:decoded.sampleRate,sourceSampleRate:info.reported_sample_rate_hz,channels:decoded.numberOfChannels,channelIndex:channel,frames:samples.length,samples,duration:samples.length/decoded.sampleRate,scaffoldFormatPass:false,sourceInfo:info,decodeInfo:{method:'OfflineAudioContext.decodeAudioData',requested_sample_rate_hz:target,decoded_sample_rate_hz:decoded.sampleRate,decoded_representation:'Float32 promoted to Float64 for analysis',resampling,source_pcm_equality_verified:false,container_timeline_alignment_verified:false}};
}
return {inspect,decode};
});
