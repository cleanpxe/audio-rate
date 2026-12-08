/* User-selected, read-only folder polling. No network or background service. */
(function(root,factory){if(typeof module==='object'&&module.exports)module.exports=factory();else root.AudioRateWatch=factory();})(globalThis,function(){
'use strict';
const SCHEMA='audiorate-handoff-1',MAX_BYTES=8*1024*1024*1024;
// Window timer methods require their global receiver. Calling a saved native
// method as this.schedule()/this.cancel() gives it the watcher as its receiver.
const scheduleTimer=(callback,delay)=>globalThis.setTimeout(callback,delay);
const cancelTimer=id=>globalThis.clearTimeout(id);
const parent=p=>p.includes('/')?p.slice(0,p.lastIndexOf('/')+1):'';
const base=p=>p.split('/').at(-1);
const payload=p=>/\.(wav|m4a|csv|json)$/i.test(p)||base(p)==='checksums.sha256';
const signature=records=>JSON.stringify(records.map(r=>[r.path,r.file.size,r.file.lastModified]).sort((a,b)=>a[0].localeCompare(b[0])));
function safeRelative(path){return typeof path==='string'&&path.length>0&&path.length<=300&&!path.startsWith('/')&&!/[\\:\0]/.test(path)&&path.split('/').every(p=>p!==''&&p!=='.'&&p!=='..');}
function validateManifest(value){
  if(!value||value.schema_version!==SCHEMA||value.complete!==true)throw Error('ready.json must use audiorate-handoff-1 and complete: true.');
  if(typeof value.session_id!=='string'||!/^[A-Za-z0-9_.-]{1,100}$/.test(value.session_id))throw Error('Use a session code in ready.json.');
  if(!safeRelative(value.audio_file)||! /\.(wav|m4a)$/i.test(value.audio_file))throw Error('ready.json needs a relative WAV or M4A audio_file.');
  if(!Array.isArray(value.files)||!value.files.length||value.files.length>63)throw Error('ready.json must list 1–63 payload files.');
  const seen=new Set();let size=0;
  for(const f of value.files){
    if(!f||!safeRelative(f.path)||!payload(f.path)||base(f.path)==='ready.json'||seen.has(f.path))throw Error('Invalid or duplicate payload path in ready.json.');
    if(!Number.isSafeInteger(f.size_bytes)||f.size_bytes<0||typeof f.sha256!=='string'||!/^[a-fA-F0-9]{64}$/.test(f.sha256))throw Error('Each payload needs size_bytes and SHA-256.');
    seen.add(f.path);size+=f.size_bytes;
  }
  if(size>MAX_BYTES)throw Error('Completed session exceeds the 8 GiB limit.');
  if(!seen.has(value.audio_file))throw Error('The declared audio_file must be in files.');
  return value;
}
async function scanDirectory(handle){
  if(handle.queryPermission&&await handle.queryPermission({mode:'read'})!=='granted'){const error=Error('Folder read permission is unavailable. Reconnect the folder.');error.name='NotAllowedError';throw error;}
  const records=[];let count=0;
  async function walk(dir,prefix,depth){
    for await(const entry of dir.values()){
      if(++count>2000)throw Error('Use a dedicated inbox with fewer than 2,000 entries.');
      if(entry.name.startsWith('.')||entry.name==='__MACOSX'||entry.name.endsWith('_analysis'))continue;
      const path=prefix+entry.name;if(!safeRelative(path))continue;
      if(entry.kind==='directory'){if(depth<3)await walk(entry,path+'/',depth+1);}
      else if(entry.kind==='file'&&(payload(path)||/\.zip$/i.test(path))&&!/_analysis\.zip$/i.test(path)){
        try{records.push({path,file:await entry.getFile()});}catch(e){if(e.name!=='NotFoundError')throw e;}
      }
    }
  }
  await walk(handle,'',0);return records;
}
function wrapped(record){const f=record.file;return {name:f.name||base(record.path),size:f.size,lastModified:f.lastModified,webkitRelativePath:record.path,arrayBuffer:()=>f.arrayBuffer(),blob:f,...(typeof f.slice==='function'?{slice:(start,end)=>f.slice(start,end)}:{})};}
async function discover(records,mode='completed'){
  const candidates=[],issues=[],byPath=new Map(records.map(r=>[r.path,r]));
  if(mode==='completed'){
    for(const marker of records.filter(r=>base(r.path)==='ready.json')){
      try{
        if(marker.file.size>131072)throw Error('ready.json exceeds 128 KB.');
        const text=new TextDecoder().decode(await marker.file.arrayBuffer()),manifest=validateManifest(JSON.parse(text)),prefix=parent(marker.path),selected=[];
        for(const f of manifest.files){const record=byPath.get(prefix+f.path);if(!record)throw Error('Waiting for '+f.path);if(record.file.size!==f.size_bytes)throw Error('Waiting for final size: '+f.path);selected.push(record);}
        candidates.push({id:marker.path,label:manifest.session_id,kind:'completed',fingerprint:text+'\n'+signature([...selected,marker]),modified:Math.max(marker.file.lastModified||0,...selected.map(r=>r.file.lastModified||0)),files:[...selected,marker].map(wrapped),preferredAudioPath:prefix+manifest.audio_file,expectedFiles:manifest.files.map(f=>({...f,path:prefix+f.path})),manifest,markerPath:marker.path});
      }catch(e){issues.push({path:marker.path,message:e.message});}
    }
  }else if(mode==='stable'){
    for(const record of records.filter(r=>/\.(wav|m4a|zip)$/i.test(r.path))){
      if(!record.file.size)continue;
      const isZip=/\.zip$/i.test(record.path),dir=parent(record.path);
      const companions=isZip?[]:records.filter(r=>parent(r.path)===dir&&r!==record&&(/\.csv$/i.test(r.path)||['metadata.json','checksums.sha256'].includes(base(r.path))));
      const selected=[record,...companions];
      if(selected.length>64||selected.reduce((n,r)=>n+r.file.size,0)>MAX_BYTES){issues.push({path:record.path,message:'File group exceeds the import limit.'});continue;}
      candidates.push({id:record.path,label:record.path,kind:'stable',fingerprint:signature(selected),modified:Math.max(...selected.map(r=>r.file.lastModified||0)),files:selected.map(wrapped),preferredAudioPath:isZip?null:record.path,expectedFiles:null});
    }
  }else throw Error('Unknown watch mode.');
  return {candidates,issues};
}
async function verifyExpected(collection,expected,hashFile,options={}){
  if(!expected)return;
  for(const e of expected){const actual=collection.files.find(f=>f.path===e.path);if(!actual||actual.size!==e.size_bytes)throw Error('Incomplete handoff payload: '+e.path);if(await hashFile(actual,options)!==e.sha256.toLowerCase())throw Error('Handoff SHA-256 mismatch: '+e.path);}
  for(const e of expected)collection.covered.add(e.path);
}
class FolderWatcher {
  constructor({onCandidate,onUpdate=()=>{},canImport=()=>true,now=()=>Date.now(),scan=scanDirectory,pollMs=3000,settleMs=3000,schedule=scheduleTimer,cancel=cancelTimer}={}){
    this.onCandidate=onCandidate;this.onUpdate=onUpdate;this.canImport=canImport;this.now=now;this.scan=scan;this.pollMs=pollMs;this.settleMs=settleMs;this.schedule=schedule;this.cancel=cancel;
    this.active=false;this.handle=null;this.mode='completed';this.generation=0;this.timer=null;this.running=false;this.tracked=new Map();this.sequence=0;this.lastShown=0;this.lastScan=null;this.lastLoaded=null;this.message='Choose a folder to start auto-import.';
  }
  report(extra={}){this.onUpdate({active:this.active,folder:this.handle?.name||null,mode:this.mode,lastScan:this.lastScan,lastLoaded:this.lastLoaded,message:this.message,items:[...this.tracked.values()].sort((a,b)=>b.sequence-a.sequence).slice(0,8).map(t=>({label:t.candidate.label,status:t.status,error:t.error||null})),...extra});}
  async start(handle,mode='completed'){
    this.stop();this.handle=handle;this.mode=mode;this.active=true;this.tracked.clear();this.sequence=0;this.lastShown=0;this.lastLoaded=null;this.lastScan=null;this.message='Watching '+handle.name;this.report();await this.tick();
  }
  stop(message='Auto-import stopped.') {this.active=false;this.generation++;if(this.timer!==null)this.cancel(this.timer);this.timer=null;this.message=message;this.report();}
  async scanNow({retry=false}={}){if(retry)for(const t of this.tracked.values())if(t.status==='Failed'){t.status='Waiting';t.failed=false;}if(this.timer!==null)this.cancel(this.timer);this.timer=null;await this.tick();}
  async tick(){
    if(!this.active||this.running)return;const token=this.generation;this.running=true;
    try{
      if(!this.canImport()){this.message='Watching paused while the page is hidden or busy.';this.report();return;}
      const records=await this.scan(this.handle);if(!this.active||token!==this.generation)return;
      const found=await discover(records,this.mode);if(!this.active||token!==this.generation)return;
      const now=this.now();this.lastScan=new Date(now).toISOString();
      const present=new Set();
      for(const c of found.candidates.sort((a,b)=>a.modified-b.modified||a.id.localeCompare(b.id))){
        present.add(c.id);let t=this.tracked.get(c.id);
        if(!t||t.candidate.fingerprint!==c.fingerprint){t={candidate:c,since:now,sequence:++this.sequence,status:'Waiting',loaded:false,failed:false};this.tracked.set(c.id,t);}else t.candidate=c;
        if(t.sequence<=this.lastShown&&!t.loaded)t.status='Older arrival';else if(!t.loaded&&!t.failed)t.status=now-t.since>=this.settleMs?'Ready':'Waiting for stable files';
      }
      for(const key of this.tracked.keys())if(!present.has(key))this.tracked.delete(key);
      const ready=[...this.tracked.values()].filter(t=>!t.loaded&&!t.failed&&t.sequence>this.lastShown&&now-t.since>=this.settleMs).sort((a,b)=>b.sequence-a.sequence);
      this.message=found.issues.length?found.issues[0].path+': '+found.issues[0].message:this.mode==='completed'?'Watching for complete ready.json sessions.':'Watching for stable WAV, M4A or session ZIP files.';
      if(ready.length){
        const t=ready[0];t.status='Importing';this.report();
        let result;try{result=await this.onCandidate(t.candidate,()=>this.active&&token===this.generation);}catch(e){result={ok:false,error:e.message};}
        if(!this.active||token!==this.generation)return;
        if(result?.ok){t.loaded=true;t.status='Imported';this.lastShown=t.sequence;this.lastLoaded={label:t.candidate.label,at:new Date(this.now()).toISOString()};this.message='Imported '+t.candidate.label;for(const other of this.tracked.values())if(other.sequence<this.lastShown&&!other.loaded)other.status='Older arrival';}
        else if(result?.reason==='busy'){t.status='Ready';this.message='Waiting for the current analysis/export to finish.';}
        else if(result?.reason==='cancelled'){t.status='Waiting';}
        else {t.failed=true;t.status='Failed';t.error=result?.error||'Import failed';this.message=t.error+' — fix the files, then use Scan / retry.';}
      }
      this.report({issues:found.issues});
    }catch(e){if(token===this.generation){this.stop('Folder scan stopped: '+e.message);}}
    finally{this.running=false;if(this.active){this.timer=this.schedule(()=>{this.timer=null;this.tick();},this.pollMs);}}
  }
}
return {SCHEMA,validateManifest,scanDirectory,discover,verifyExpected,FolderWatcher};
});
