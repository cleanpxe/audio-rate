// Optional real-browser acceptance: requires Playwright and Chrome. Synthetic data only.
const {chromium}=require('playwright');
const fs=require('node:fs/promises'),os=require('node:os'),path=require('node:path'),{execFileSync}=require('node:child_process');
const root=path.resolve(__dirname,'../..'),{wav}=require(root+'/AudioRate-analysis-ui/tests/helpers.cjs');
(async()=>{
 const temp=await fs.mkdtemp(path.join(os.tmpdir(),'audiorate-browser-'));
 let browser,monitoring=false,monitor;
 try{
  const frames=48000*3900,header=wav([new Float64Array(8)],48000).slice(0,44),v=new DataView(header.buffer);v.setUint32(4,frames*2+36,true);v.setUint32(40,frames*2,true);
  const audio=path.join(temp,'audio_A.wav'),h=await fs.open(audio,'w');await h.write(header);await h.truncate(44+frames*2);await h.close();
  const metadata={schema_version:2,bundle_id_local:'TEST_BROWSER_SYNTHETIC',audio:{file:'audio_A.wav'},audio_anchor:{host_time_ns:186721000000000,sample_time:8146221572,sample_rate:48000},readbacks:{session_sample_rate:48000}};
  await fs.writeFile(path.join(temp,'metadata.json'),JSON.stringify(metadata));await fs.writeFile(path.join(temp,'events.csv'),'host_time_ns,label\n186722000000000,one second\n');
  browser=await chromium.launch({executablePath:process.env.CHROME_EXECUTABLE||undefined,headless:true});
  const page=await browser.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));await page.goto('file://'+root+'/AudioRate-analysis-ui/AudioRate-demo.html');
  const cdp=await browser.newBrowserCDPSession();let peak=0,peakSingle=0,peakProcesses=[],peakPhase=null;monitoring=true;
  monitor=(async()=>{while(monitoring){const p=await cdp.send('SystemInfo.getProcessInfo');const ids=p.processInfo.filter(p=>p.type==='renderer').map(p=>p.id);if(ids.length){const rss=execFileSync('ps',['-o','rss=','-p',ids.join(',')],{encoding:'utf8'}).trim().split(/\s+/).map(Number);peakSingle=Math.max(peakSingle,...rss.map(n=>n*1024));const total=rss.reduce((a,b)=>a+b,0)*1024;if(total>peak){peak=total;peakProcesses=ids.map((id,i)=>({id,rss_MiB:rss[i]/1024}));peakPhase=await page.locator('#statusText').textContent();}}await new Promise(r=>setTimeout(r,250));}})();
  await page.locator('#filesInput').setInputFiles([audio,path.join(temp,'metadata.json'),path.join(temp,'events.csv')]);
  await page.waitForFunction(()=>!state.busy&&state.audio?.frames===187200000,{},{timeout:180000});
  const result=await page.evaluate(()=>({frames:state.audio.frames,intervals:state.rows.length,event:state.audio.events[0].time_s,session_id:analysisManifest().session_id,warnings:state.audio.warnings,blocks:state.audio.reader.blocks.length}));
  monitoring=false;await monitor;console.log(JSON.stringify({result,peakSingleRendererRSS_MB:peakSingle/1e6,peakAggregateRendererRSS_MB:peak/1e6,peakProcesses,peakPhase,errors}));
  if(result.intervals!==390||result.event!==1||peakSingle>=500000000||errors.length)throw Error('Browser acceptance failed');
  await page.screenshot({path:process.env.DASHBOARD_SCREENSHOT||path.join(temp,'dashboard.png'),fullPage:true});
 }finally{monitoring=false;if(monitor)await monitor.catch(()=>{});if(browser)await browser.close();await fs.rm(temp,{recursive:true,force:true});}
})().catch(e=>{console.error(e);process.exitCode=1;});
