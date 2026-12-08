'use strict';
function wav(channels,rate=16000,bits=16,format=1){
  const frames=channels[0].length,step=bits/8,align=step*channels.length;
  const bytes=new Uint8Array(44+frames*align),v=new DataView(bytes.buffer);
  const tag=(p,s)=>{for(let i=0;i<s.length;i++)v.setUint8(p+i,s.charCodeAt(i))};
  tag(0,'RIFF');v.setUint32(4,bytes.length-8,true);tag(8,'WAVE');tag(12,'fmt ');v.setUint32(16,16,true);v.setUint16(20,format,true);v.setUint16(22,channels.length,true);v.setUint32(24,rate,true);v.setUint32(28,rate*align,true);v.setUint16(32,align,true);v.setUint16(34,bits,true);tag(36,'data');v.setUint32(40,frames*align,true);
  for(let i=0;i<frames;i++)for(let c=0;c<channels.length;c++){const p=44+i*align+c*step,x=channels[c][i];if(format===3){if(bits===32)v.setFloat32(p,x,true);else v.setFloat64(p,x,true);}else if(bits===8)v.setUint8(p,Math.round(x*128+128));else if(bits===16)v.setInt16(p,Math.round(x*32768),true);else if(bits===24){const n=Math.round(x*8388608);v.setUint8(p,n&255);v.setUint8(p+1,(n>>8)&255);v.setUint8(p+2,(n>>16)&255);}else v.setInt32(p,Math.round(x*2147483648),true);}
  return bytes;
}
function file(name,bytes,path=''){return {name,size:bytes.length,webkitRelativePath:path,arrayBuffer:async()=>bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.length),slice:(start,end)=>({arrayBuffer:async()=>bytes.buffer.slice(bytes.byteOffset+start,bytes.byteOffset+end)})};}
const text=s=>new TextEncoder().encode(s);
module.exports={wav,file,text};
