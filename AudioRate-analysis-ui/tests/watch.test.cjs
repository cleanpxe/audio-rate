'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const W=require('../src/watch.js'),IO=require('../src/io.js');
const {wav,file,text}=require('./helpers.cjs');
const bytes=wav([new Float64Array(160).fill(.25)]);

test('default watcher timers retain browser ownership during start, scan, reconnect and stop',async()=>{
  // Node timers accept any receiver. Browser-style guards reproduce the real
  // failure when an unbound Window method is called as watcher.schedule().
  const context=vm.createContext({TextDecoder});
  vm.runInContext(`
    let nextTimer=0;const pending=new Map(),cancelled=[];
    globalThis.setTimeout=function(callback,delay){
      'use strict';if(this!==globalThis)throw new TypeError('Illegal invocation');
      const id=++nextTimer;pending.set(id,{callback,delay});return id;
    };
    globalThis.clearTimeout=function(id){
      'use strict';if(this!==globalThis)throw new TypeError('Illegal invocation');
      cancelled.push(id);pending.delete(id);
    };
  `,context);
  vm.runInContext(fs.readFileSync(path.join(__dirname,'../src/watch.js'),'utf8'),context);
  const result=await vm.runInContext(`(async()=>{
    const watcher=new AudioRateWatch.FolderWatcher({scan:async()=>[],onCandidate:async()=>({ok:true})});
    await watcher.start({name:'Inbox'},'stable');
    const first=watcher.timer,delay=pending.get(first).delay;
    await watcher.scanNow();const rescanned=watcher.timer!==first;
    await watcher.start({name:'Second inbox'},'stable');
    watcher.stop();
    return {delay,rescanned,cancellations:cancelled.length,pending:pending.size,active:watcher.active};
  })()`,context);
  assert.equal(result.delay,3000);assert.equal(result.rescanned,true);
  assert.equal(result.cancellations,3);assert.equal(result.pending,0);assert.equal(result.active,false);
});
function record(path,body=bytes,modified=100){return {path,file:{...file(path.split('/').at(-1),body,path),lastModified:modified}};}
async function completed(prefix='P01',modified=100){
  const manifest={schema_version:W.SCHEMA,complete:true,session_id:prefix,audio_file:'audio_A.wav',files:[{path:'audio_A.wav',size_bytes:bytes.length,sha256:await IO.hash(bytes)}]};
  return [record(prefix+'/audio_A.wav',bytes,modified),record(prefix+'/ready.json',text(JSON.stringify(manifest)),modified)];
}
function harness(initial=[],options={}){
  let now=0,records=initial,allowed=true;const imported=[],updates=[];
  const watcher=new W.FolderWatcher({now:()=>now,scan:async()=>records,canImport:()=>allowed,schedule:()=>1,cancel:()=>{},onUpdate:s=>updates.push(s),onCandidate:async c=>{imported.push(c);return {ok:true}},...options});
  return {watcher,imported,updates,setRecords:r=>records=r,setAllowed:v=>allowed=v,start:mode=>watcher.start({name:'Inbox'},mode),advance:async ms=>{now+=ms;await watcher.scanNow()}};
}

test('completed handoffs require declared payloads, sizes, safe paths and matching SHA-256',async()=>{
  const records=await completed(),marker=records[1];
  let found=await W.discover([marker]);assert.equal(found.candidates.length,0);assert.match(found.issues[0].message,/Waiting for/);
  found=await W.discover([record('P01/audio_A.wav',bytes.slice(0,-1)),marker]);assert.match(found.issues[0].message,/final size/);
  found=await W.discover(records);assert.equal(found.candidates.length,1);
  const c=found.candidates[0],collection=await IO.readSelection(c.files);assert.equal(c.preferredAudioPath,'P01/audio_A.wav');await W.verifyExpected(collection,c.expectedFiles,IO.hashFile);
  const bad=collection.files.find(f=>f.path.endsWith('.wav'));const altered=await IO.readBytes(bad);bad.bytes=altered.slice();bad.bytes[50]^=1;delete bad.sha256;
  await assert.rejects(W.verifyExpected(collection,c.expectedFiles,IO.hashFile),/SHA-256 mismatch/);
  for(const patch of [{complete:false},{audio_file:'../audio_A.wav'},{files:[{path:'/audio_A.wav',size_bytes:1,sha256:'0'.repeat(64)}]},{files:[{path:'audio_A.wav',size_bytes:1,sha256:'missing'}]}])assert.throws(()=>W.validateManifest({...c.manifest,...patch}));
});

test('growing files reset the stability timer; unchanged files import only once',async()=>{
  const h=harness([record('test.wav',bytes.slice(0,-10))]);await h.start('stable');
  await h.advance(2000);assert.equal(h.imported.length,0);
  h.setRecords([record('test.wav',bytes,200)]);await h.advance(2000);assert.equal(h.imported.length,0);
  await h.advance(2999);assert.equal(h.imported.length,0);await h.advance(1);assert.equal(h.imported.length,1);
  await h.advance(6000);assert.equal(h.imported.length,1);
  h.setRecords([record('test.wav',bytes,300)]);await h.advance(3000);await h.advance(3000);assert.equal(h.imported.length,2);
});

test('initial inbox loads the newest completed session, never rewinds, then accepts a new arrival',async()=>{
  const initial=[...await completed('P01',100),...await completed('P02',200)],h=harness(initial);
  await h.start('completed');await h.advance(3000);assert.equal(h.imported[0].label,'P02');
  await h.advance(3000);assert.equal(h.imported.length,1);assert.equal(h.updates.at(-1).items.find(i=>i.label==='P01').status,'Older arrival');
  h.setRecords([...initial,...await completed('P03',300)]);await h.advance(3000);await h.advance(3000);assert.equal(h.imported[1].label,'P03');
});

test('failed import waits for an explicit retry; busy or hidden pages defer scanning',async()=>{
  let calls=0;const h=harness(await completed(),{onCandidate:async()=>++calls===1?{ok:false,error:'Test decoder error'}:{ok:true}});
  h.setAllowed(false);await h.start('completed');await h.advance(4000);assert.equal(h.watcher.tracked.size,0);
  h.setAllowed(true);await h.advance(3000);await h.advance(3000);assert.equal(calls,1);assert.equal(h.updates.at(-1).items[0].status,'Failed');
  await h.advance(3000);assert.equal(calls,1);await h.watcher.scanNow({retry:true});assert.equal(calls,2);assert.equal(h.updates.at(-1).items[0].status,'Imported');
});

test('stopping in-flight work invalidates commit and prevents concurrent imports',async()=>{
  let release,guard,calls=0;const h=harness(await completed(),{onCandidate:async(c,canCommit)=>{calls++;guard=canCommit;await new Promise(resolve=>release=resolve);return {ok:true}}});
  await h.start('completed');const pending=h.advance(3000);while(!release)await new Promise(setImmediate);
  assert.equal(guard(),true);await h.watcher.scanNow();assert.equal(calls,1);
  h.watcher.stop();assert.equal(guard(),false);release();await pending;assert.equal(h.watcher.lastLoaded,null);assert.equal(h.watcher.active,false);
});

test('folder scans ignore unfinished/exported files and permission loss stops watching',async()=>{
  const entry=(name)=>({kind:'file',name,getFile:async()=>record(name).file});
  const dir=(name,children)=>({kind:'directory',name,async *values(){yield* children}});
  const inbox=dir('Inbox',[entry('partial.wav.part'),entry('.hidden.wav'),entry('old_analysis.zip'),dir('session',[entry('audio_A.wav'),entry('metadata.json')]),dir('old_analysis',[entry('original.wav')])]);
  inbox.queryPermission=async()=> 'granted';
  assert.deepEqual((await W.scanDirectory(inbox)).map(r=>r.path),['session/audio_A.wav','session/metadata.json']);
  inbox.queryPermission=async()=> 'denied';await assert.rejects(W.scanDirectory(inbox),/permission/);
  const h=harness([],{scan:()=>W.scanDirectory(inbox)});await h.start('completed');assert.equal(h.watcher.active,false);assert.match(h.watcher.message,/permission/);
});
