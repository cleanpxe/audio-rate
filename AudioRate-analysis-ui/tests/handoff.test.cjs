'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs/promises'),os=require('node:os'),path=require('node:path');
const {execFileSync}=require('node:child_process');
const W=require('../src/watch.js'),IO=require('../src/io.js');
const {wav,file}=require('./helpers.cjs');

test('desktop marker helper produces a verifiable handoff without changing payloads',async()=>{
  const temp=await fs.mkdtemp(path.join(os.tmpdir(),'audiorate-handoff-'));
  try{
    const folder=path.join(temp,'P01_test');await fs.mkdir(folder);
    const audio=wav([new Float64Array(160).fill(.25)]),metadata=Buffer.from('{"participant_id":"P01"}');
    await fs.writeFile(path.join(folder,'audio_A.wav'),audio);await fs.writeFile(path.join(folder,'metadata.json'),metadata);
    const helper=path.join(__dirname,'../tools/mark_ready.py');
    execFileSync('python3',[helper,folder,'--audio','audio_A.wav']);
    const records=[];for(const name of await fs.readdir(folder)){const body=await fs.readFile(path.join(folder,name));records.push({path:'P01_test/'+name,file:{...file(name,body),lastModified:100}});}
    const candidate=(await W.discover(records)).candidates[0];assert.ok(candidate);assert.equal(candidate.manifest.files.length,2);
    await W.verifyExpected(await IO.readSelection(candidate.files),candidate.expectedFiles,IO.hashFile);
    assert.deepEqual(new Uint8Array(await fs.readFile(path.join(folder,'audio_A.wav'))),audio);
    assert.throws(()=>execFileSync('python3',[helper,folder,'--audio','audio_A.wav'],{stdio:'pipe'}),/already exists/);
  }finally{await fs.rm(temp,{recursive:true,force:true});}
});

test('marker accepts a 450 MB session and hashes it without whole-file reads',async()=>{
  const temp=await fs.mkdtemp(path.join(os.tmpdir(),'audiorate-large-handoff-'));
  try{
    const handle=await fs.open(path.join(temp,'audio_A.wav'),'w');await handle.truncate(450000000);await handle.close();
    execFileSync('python3',[path.join(__dirname,'../tools/mark_ready.py'),temp,'--audio','audio_A.wav','--session-id','TEST_LARGE']);
    const manifest=JSON.parse(await fs.readFile(path.join(temp,'ready.json'),'utf8'));
    W.validateManifest(manifest);assert.equal(manifest.files[0].size_bytes,450000000);
  }finally{await fs.rm(temp,{recursive:true,force:true});}
});
