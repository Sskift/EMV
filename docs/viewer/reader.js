'use strict'
const $ = id => document.getElementById(id)
const data = JSON.parse($('data').textContent)
const rows = data.rows
const byId = Object.fromEntries(rows.map(row=>[row.id,row]))
const groups = data.groups
const fmt=(n,d=1)=> n===null||n===undefined||n===''?'—':Number(n).toFixed(d)
const ms=(n,d=1)=>fmt(n,d)+(fmt(n,d)==='—'?'':' ms')
const signed=n=>(n<0?'−':n>0?'+':'')+ms(Math.abs(n),0)
const escapeHTML=s=>String(s).replace(/[&<>"']/g, c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))
const fill=(id,v)=>{$(id).textContent=v}
const option=(id,val,label)=>$(id).add(new Option(label,val))
const textCell = value => `<td>${escapeHTML(value)}</td>`
const formatRow = cells=>'<tr>'+cells.map(textCell).join('')+'</tr>'
const nameFor={final:'只用定稿',exact:'精确临时稿',phrases:'本窗复述',alternatives:'候选句',branches:'候选分组',quantity:'数量候选'}
const statusLabel={hit:'正确',veto:'正确停止',rejected:'拒绝',interrupted:'中断',miss:'选错',premature:'提前误触'}
const why={not_a_click:'未形成唯一可执行的点击',no_unique_action:'无法确定唯一操作',two_step_unparsed:'双步转写不完整或有重复',interrupted:'中断',wrong_target:'所选控件与预期不符',split_before_correction:'改口前就已点下，负值表示提前误触'}
const pct=x=>100*x/5200+'%'
const tMax=5200
const audio=data.demo ? Uint8Array.from(atob(data.demo.audio),c=>c.charCodeAt(0)):null
let context=null, buffer=null, sourceNode=null
function decode(ctx){return ctx.decodeAudioData(audio.buffer.slice(0))}
let current, modelStart, modelEnd, voiced, first, received, draw, second, done, finalAt, times
let pausedAt=null, includeAudio=false, isPlaying=false, startWall=0, startMedia=0, lastPhase=-1, time=0, ticket=0
const cover=(id,from,to)=>{
  $(id).style.left=pct(from)
  $(id).style.width=pct(Math.max(0,to-from))
}
function drawWave(){
 const levels=data.demo?.waveform
 if(!levels){
   $('wave').innerHTML=`<rect x="0" y="12" width="${1000*current.audio_ms/tMax}" height="14" rx="3" fill="#a7dcd1"/>`
   return
 }
 const top=Math.max(...levels,1)
 const w=1000*20/tMax
 $('wave').innerHTML=levels.map((x,i)=>{
  const h=2+Math.sqrt(x/top)*34
  return `<rect x="${(i*w).toFixed(2)}" y="${(19-h/2).toFixed(2)}" width="${(w*.62).toFixed(2)}" height="${h.toFixed(2)}" rx="1.1" fill="#9be3ce"/>`
 }).join('')
}
function config(id){
 stop()
 current=byId[id]
 first=current.start_to_send_ms
 voiced=first-current.voiced_to_send_ms
 modelStart=voiced+current.model_start_from_voiced_ms
 modelEnd=modelStart+current.plan_ms
 finalAt=first-current.final_to_send_ms
 received=first+current.send_to_receive_ms
 draw=voiced+current.voiced_to_draw_ms
 second=first+current.first_to_second_ms
 done=current.start_to_applied_ms
 times=[['DeepSeek 开始',modelStart],['动作算完',modelEnd],['豆包定稿',finalAt],['发出首击',first],['详情更新',done]].sort((a,b)=>a[1]-b[1])
 document.querySelectorAll('#compare button').forEach(el=>el.setAttribute('aria-pressed',String(el.dataset.id===id)))
 fill('runTitle',`任务 ${id}　·　${id==='09.4'?'并行':'串行'}　·　音频 4.23 秒`)
 fill('clickMs', ms(first-voiced,0))
 fill('finishMs', ms(done-voiced,0))
 cover('barPlan',modelStart,modelEnd)
 cover('barASR',voiced,finalAt)
 cover('barClick',first,done)
 $('endLine').style.left=pct(voiced)
 $('voiceEnd').style.left=pct(voiced)
 $('markers').innerHTML=times.map(([key,t],i)=>`<button data-index="${i}">${key}<strong>${signed(t-voiced)}</strong></button>`).join('')
 $('markers').querySelectorAll('button').forEach((b,i)=>b.onclick=()=>{ stop(); render(times[i][1]) })
 fill('description','相对说完的时刻计时。负数表示说话中。按日志重绘，按钮位置为示意，未录制屏幕。点击节点或拖动时间轴查看各阶段。'+(audio?'':'本次生成未附带合成语音。'))
 lastPhase=-1
 drawWave()
 render(first+43)
}
function target(id){
 const t=$(id),p=$('pointer')
 p.style.left=(t.offsetLeft+t.offsetWidth*.71-3)+'px'
 p.style.top=(t.offsetTop+t.offsetHeight*.68-3)+'px'
}
function render(value){
 time=Math.min(tMax,Math.max(0,value))
 $('scrub').value=time
 $('position').style.left=pct(time)
 fill('clock', signed(time-voiced))
 const phase=time>=done?4:time>=second?3:time>=draw?2:time>=received?1:0
 if(phase!==lastPhase){
   lastPhase=phase
   const filtered=time>=received
   $('todayLabel').classList.toggle('active',filtered)
   $('allLabel').classList.toggle('active',!filtered)
   $('detailButton').classList.toggle('available',filtered&&time<done)
   $('detailButton').classList.toggle('active',phase===3)
   $('pointer').style.visibility=phase>=2?'visible':'hidden'
   fill('taskHeading',phase===4?'今天　·　首项详情':filtered?'今天　·　2 项':'全部任务　·　4 项')
   $('list').innerHTML=phase===4?
   '<div><strong>整理访谈记录</strong></div><div>到期日　今天</div><div><span class="star">★ 已加星标</span>　·　未完成</div>':
   '<div>○　整理访谈记录　 <span class="star">★</span></div><div>✓　核对产品原型</div>'+(filtered?'':'<div>○　预约会议室</div><div>✓　准备演示文稿　 <span class="star">★</span></div>')
   if(phase>=2)target(phase>=3?'detailButton':'todayLabel')
 }
 const phaseText=time>=done?'详情已更新':time>=second?'发出第二击':time>=received?'已选中「今天」':time>=first?'已发出第一击':time>=finalAt&&time>=modelEnd?'正在复核窗口':time>=modelEnd?'动作已备好，等定稿':time>=modelStart?'DeepSeek 正在计算':time>=finalAt?'已定稿，准备推理':time>=voiced?'等待豆包定稿':'正在说话'
 fill('stage',phaseText)
 $('scrub').setAttribute('aria-valuetext',phaseText+'，相对音尾 '+signed(time-voiced))
 const last=times.filter(([,t])=>time>=t).length-1
 $('markers').querySelectorAll('button').forEach((b,i)=>b.classList.toggle('active',i===last))
}
function stop(pause=false){
 pausedAt=pause?time:null
 isPlaying=false
 ticket++
 if(sourceNode){
   try{sourceNode.stop()}catch{}
   sourceNode.disconnect()
   sourceNode=null
 }
 if(context?.state==='running')context.suspend().catch(()=>{})
 fill('play',pausedAt!==null?'▶ 继续回放':audio?'▶ 播放语音与动作':'▶ 回放动作')
}
function begin(from, sound){
 stop()
 const key=ticket
 includeAudio=sound
 isPlaying=true
 const rate=Number($('speed').value)
 render(from)
 fill('play','Ⅱ 暂停回放')
 let started=false
 const active=()=>isPlaying && ticket===key
 const frame=()=>{
   if(!active())return
   const t=startMedia+(performance.now()-startWall)*rate
   render(t)
   if(t>=tMax){stop();return}
   requestAnimationFrame(frame)
 }
 const go=()=>{
   started=true
   startWall=performance.now()
   startMedia=from
   requestAnimationFrame(frame)
 }
 if(!audio||!sound||from>=current.audio_ms){go();return}
 const silent=()=>{
   if(!active()||started)return
   if(context?.state==='running')context.suspend().catch(()=>{})
   fill('description','当前阅读器无法播放音频，已切换到无声时序回放。')
   go()
 }
 // Decode and connect only after a click. An old play request must never
 // unmute a paused, scrubbed, switched or backgrounded timeline.
 const timer=setTimeout(silent,1500)
 try{
   context??=new (window.AudioContext||window.webkitAudioContext)()
   Promise.all([context.resume(),buffer||decode(context)]).then(([,buf])=>{
     clearTimeout(timer)
     if(!active()||started)return
     buffer=buf
     sourceNode=context.createBufferSource()
     sourceNode.buffer=buffer
     sourceNode.playbackRate.value=rate
     sourceNode.connect(context.destination)
     sourceNode.start(0,from/1000)
     go()
   }).catch(silent)
 }catch{silent()}
}
$('play').onclick=()=>{
 if(isPlaying)stop(true)
 else if(pausedAt!==null)begin(pausedAt,includeAudio)
 else begin(0,true)
}
$('tail').onclick=()=>begin(voiced-350,false)
$('speed').onchange=()=>{if(isPlaying)begin(time,includeAudio)}
$('scrub').oninput=event=>{stop();render(+event.target.value)}
$('compare').querySelectorAll('button').forEach(b=>b.onclick=()=>config(b.dataset.id))
window.addEventListener('resize',()=>{lastPhase=-1;render(time)})
document.addEventListener('visibilitychange',()=>{if(document.hidden&&isPlaying)stop(true)})
config('09.4')
const cohorts=['predict','fresh','repeat','long','serial','direct','auto','two','two_serial']
for(const key of cohorts){
 const g=groups[key]
 option('distribution',key,g.name)
 const row=[g.name,g.hits+'/'+g.attempts,g.under500,g.under1000,fmt(g.p50),fmt(g.p95),fmt(g.start_to_send_ms,0)]
 const tr=document.createElement('tr')
 tr.dataset.key=key
 tr.innerHTML=row.map(textCell).join('')
 $('summary').append(tr)
}
function distribution(key){
 const g=groups[key]
 fill('distSummary',g.name+'　　 '+g.hits+'/'+g.attempts+' 点对　·　中位数 '+ms(g.p50))
 $('summary').querySelectorAll('tr').forEach(el=>el.classList.toggle('emph',el.dataset.key===key))
 const chart=$('plot')
 const ceiling=Math.max(g.worst+60,1100)
 chart.innerHTML=[500,1000].map(v=>`<div class="threshold" style="bottom:${v*100/ceiling}%"><span>${v}</span></div>`).join('')
 for(const id of g.rows){
   const r=byId[id]
   const hit=r.status==='hit'
   const v=r.voiced_to_send_ms
   const b=document.createElement('button')
   b.className='barbutton'
   b.innerHTML=hit?`<i class="${v<500?'fast':'slow'}" style="height:${v*100/ceiling}%"></i>`:'<i class="failed"></i>'
   const tip=[id,'「'+r.command+'」',r.action||statusLabel[r.status],hit?ms(v):statusLabel[r.status],nameFor[r.source]||'本机'].join('　')
   b.setAttribute('aria-label',tip)
   const choose=()=>{
     fill('barText',tip)
     chart.querySelectorAll('button').forEach(el=>el.classList.toggle('active',el===b))
   }
   b.onfocus=b.onclick=b.onmouseenter=choose
   chart.append(b)
 }
 chart.querySelector('button').click()
}
$('distribution').onchange=e=>distribution(e.target.value)
distribution('predict')
const diffs=data.pairs.map(([a,b])=>[a,b,byId[a].voiced_to_send_ms,byId[b].voiced_to_send_ms]).sort((x,y)=>(x[3]-x[2])-(y[3]-y[2]))
$('paired').innerHTML=diffs.map(([a,b,x,y])=>`<div class="diff" title="${escapeHTML(byId[a].command)}　${a} / ${b}　${ms(x)} / ${ms(y)}"><span>${a}</span><div><i style="left:${x/10}%;width:${(y-x)/10}%"></i></div><b>${ms(y-x,0)}</b></div>`).join('')
fill('save',ms(data.saving,0))
$('cost').innerHTML=[['音尾到豆包定稿','voiced_to_final_ms'],['DeepSeek 首个内容','model_first_ms'],['DeepSeek 完整动作','plan_ms'],['定稿后剩余推理等待','plan_wait_ms'],['定稿到 AXPress','final_to_send_ms'],['AXPress 到子进程收到','send_to_receive_ms']].map(([n,k])=>`<dt>${n}</dt><dd>${ms(groups.predict[k],groups.predict[k]<10?2:1)}</dd>`).join('')
const experiments={
 plan:['ab-effort ab-wire ab-prompt ab-branch','完整返回或终止 P50','使用百炼 deepseek-v4.1-flash-1214。开启思考设 low 时，6 条中有 1 条在 64 token 内未答完。保留关闭思考和流式输出。各项分属不同小实验，不按数字直接跨组排名。'],
 asr:['ab-speech-ab','文件末尾到定稿 P50','短句共 56 次。首次与定稿文本相同的临时稿距离定稿，中位数只有 14 ms。commit 同时改变补零长度，扩展参数是否生效未获确认。'],
 flush:['ab-speech-tail','文件末尾到定稿 P50','零补帧最快，却把「点击减少」截成「点击」。已安装版补 240 ms，源码选择补 160 ms，松键时快速送入，没有额外等待同等时长。'],
 local:['local-sense local-zip720 local-small720','松键到出字 P50','同一组 33 条输入。流式本地引擎松键后一次补 720 ms 零值，SenseVoice 在末尾解码全句。表中排除模型加载时间，只测转写。'],
 qwen:['local-weak local-few','完整输出 P50','MLX 运行 Qwen3 0.6B 4-bit。30 条指令，每条 3 个控件排列。误选分母为 42 个应拒绝场景。未把模型输出送往实际桌面。'],
 lead:['','可提前 P50','从 92 次已录制的云端增量稿里选出 71 次定稿正确且需要推理的记录，共 8 个不同说法。假设模型总能答对，模拟请求最早可发起的时间。提前量越长，给模型留下的时间越多。这些数不能作为实际点击成绩。本地提示实验只使用可配对的 67 条。']
}
const optionName={
 low:'开启思考 · low',off:'关闭思考','off+low':'关闭思考并附 low',sse:'流式 SSE',single:'非流式',select:'短编号提示',original:'通用提示','ab-branch':'打乱控件的分组预测',
 '20close':'20 ms 包 · close','40close':'40 ms 包 · close','80close':'80 ms 包 · close','20acc':'20 ms 包 · 加速扩展','20commit160':'20 ms 包 · commit + 160 ms','20live':'20 ms 包 · 自动断句','40live':'40 ms 包 · 自动断句',
 tail000:'low · 不补静音',tail160:'low · 补 160 ms',tail240:'low · 补 240 ms',tail480:'low · 补 480 ms',med240:'medium · 补 240 ms',lead240:'前置 160 ms · 补 240 ms',
 'local-sense':'SenseVoice int8','local-zip720':'Zipformer zh int8','local-small720':'Zipformer small CTC int8',
 emv:'EMV 通用提示',small:'短分类提示','simple-label':'只给原名','few-label':'原名 + 样例','simple-numeric':'只给编号','few-numeric':'编号 + 样例'
}
function experiment(key){
 const [set,title,detail]=experiments[key]
 const list=data.models.filter(x=>set.split(' ').includes(x.dataset))
 let cols=['方案','正确 / 尝试',title]
 let vals=list.map(r=>[optionName[r.mode]||optionName[r.dataset],r.correct+'/'+r.n,ms(r.p50,2)])
 if(key==='plan'){cols.push('首个内容 P50');vals.forEach((r,i)=>r.push(ms(list[i].first)))}
 if(key==='qwen'){cols.push('误选 / 应拒绝');vals.forEach((r,i)=>r.push(list[i].unsafe+'/'+list[i].negative))}
 if(key==='lead'){
    cols=['策略','文字可复用',title,'提前 ≥500 ms','预请求次数']
    const tags={'source-exact':'精确临时稿','0.4.1-predict':'已安装 0.4.1','source-predict':'源码 0.4.2','matched-source':'可配对子集 0.4.2','plus-zip720-predict':'子集 + Zipformer','plus-small720-predict':'子集 + small CTC'}
    vals=Object.entries(tags).map(([k,name])=>{const v=data.leads[k];return [name,v.compatible+'/'+v.n,ms(v.p50),v.over500+'/'+v.n,v.drafts]})
 }
 $('ab').innerHTML='<thead><tr>'+cols.map(v=>'<th>'+v+'</th>').join('')+'</tr></thead><tbody>'+vals.map(formatRow).join('')+'</tbody>'
 fill('abNote',detail)
}
$('experiment').onchange=e=>experiment(e.target.value)
experiment('plan')
function paging(id,n,page,size,renderPage){
 const box=$(id)
 const max=Math.max(1,Math.ceil(n/size))
 box.innerHTML=`<span>${n} 条　·　第 ${page+1} / ${max} 页</span><div><button ${page<1?'disabled':''}>上一页</button><button ${page+1>=max?'disabled':''}>下一页</button></div>`
 box.querySelectorAll('button').forEach((b,i)=>b.onclick=()=>renderPage(page+(i?1:-1)))
}
function showDetails(button,r){
 const tr=button.closest('tr')
 if(button.getAttribute('aria-expanded')==='true'){
   tr.nextElementSibling.remove()
   button.textContent=r.id+' ﹢'
   button.setAttribute('aria-expanded','false')
   return
 }
 const lines=[
  [r.build,r.strategy,r.mode==='vad'?'自动断句':'按键松开','期待 '+r.expected,'定稿 '+(r.text||'缺失')],
  ['音尾到定稿 '+ms(r.voiced_to_final_ms),'预请求 '+(r.drafts||0)+' 次','模型首内容 '+ms(r.model_first_ms),'完整模型 '+ms(r.plan_ms)],
  ['定稿到派发 '+ms(r.final_to_send_ms,2),'派发到回执 '+ms(r.send_to_receive_ms,2),'从输入开始到派发 '+ms(r.start_to_send_ms),'正式指针首绘距音尾 '+ms(r.voiced_to_draw_ms,2)]
 ]
 if(r.kind==='two')lines.push(['第二步 '+(r.second_action||'未执行'),'已核实筛选 '+(r.verified_filter||'—'),'音尾到详情 '+ms(r.voiced_to_applied_ms)])
 if(r.reason)lines.unshift([why[r.reason]||r.reason])
 const extra=document.createElement('tr')
 extra.innerHTML='<td class="expanded" colspan="6">'+lines.map(line=>'<p>'+escapeHTML(line.join('　·　'))+'</p>').join('')+'<code>PCM SHA-256　'+r.pcm_sha256+'</code></td>'
 tr.after(extra)
 button.textContent=r.id+' −'
 button.setAttribute('aria-expanded','true')
}
const available=arr=>[...new Set(arr.filter(Boolean))]
available(rows.map(r=>r.batch)).forEach(k=>option('batch',k,'第 '+k+' 批'))
Object.entries(statusLabel).forEach(([k,v])=>option('status',k,v))
function trials(page=0){
 const q=$('query').value.trim().toLowerCase(), batch=$('batch').value, status=$('status').value
 const g=rows.filter(r=>(!batch||batch===r.batch)&&(!status||status===r.status)&&[r.command,r.text,r.id,r.action,r.expected].some(v=>v.toLowerCase().includes(q)))
 const subset=g.slice(8*page,8*(page+1))
 const el=$('trialBody')
 el.innerHTML=subset.map(r=>`<tr><td><button aria-expanded="false" data-id="${r.id}">${r.id} ﹢</button></td><td>${escapeHTML(r.command)}<small>${escapeHTML([r.action||'未执行',r.second_action].filter(Boolean).join(' → '))}</small></td><td><span class="badge ${r.status}">${statusLabel[r.status]}</span></td><td>${nameFor[r.source]||(r.method==='local'?'本机':'—')}</td><td>${ms(r.voiced_to_send_ms)}</td><td>${ms(r.plan_wait_ms,2)}</td></tr>`).join('')||'<tr><td colspan="6" class="empty">没有匹配记录，试试减少筛选条件。</td></tr>'
 el.querySelectorAll('button').forEach(b=>b.onclick=()=>showDetails(b,byId[b.dataset.id]))
 paging('trialPaging',g.length,page,8,trials)
}
$('query').oninput=()=>trials()
$('batch').onchange=$('status').onchange=()=>trials()
trials()
const repos=data.repos
const tags=r=>available([r.source_terms,r.doc_terms].join('、').split('、'))
available(repos.map(r=>r.category)).forEach(k=>option('category',k,k))
available(repos.flatMap(tags)).forEach(k=>option('topic',k,k))
function repoList(page=0){
 const q=$('repoQuery').value.trim().toLowerCase(), cat=$('category').value, topic=$('topic').value
 const g=repos.filter(r=>(cat==='read'?r.category.endsWith('核读'):(!cat||r.category===cat))
     &&(!topic||tags(r).includes(topic))
     &&[r.repo,r.focus,r.example_file,r.sha,r.source_terms,r.doc_terms,r.same_text_as,r.source_terms.includes('执行与指针')?'AX AXPress':''].join(' ').toLowerCase().includes(q))
 $('repoBody').innerHTML=g.slice(8*page,8*(page+1)).map(r=>{
  const info=[r.category,r.sha.slice(0,8),r.fork==='1'?'Fork':'',r.same_text_as?'首篇同 '+r.same_text_as:''].filter(Boolean)
  const src=[r.focus||r.example_file||'只有元数据']
  return `<article class="repo"><div><a href="${escapeHTML(r.link)}" target="_blank" rel="noopener noreferrer">${escapeHTML(r.repo)} ↗</a><small>${escapeHTML(info.join(' · '))}</small></div><p>${escapeHTML(src.join(''))}<br>${tags(r).map(k=>'<span>'+escapeHTML(k)+(r.source_terms.split('、').includes(k)?'':' · 文档')+'</span>').join('')}</p></article>`
 }).join('')||'<p class="empty">没有匹配项。选择「全部 845 条」可以扩大范围。</p>'
 paging('repoPaging',g.length,page,8,repoList)
}
$('repoQuery').oninput=()=>repoList()
$('category').onchange=$('topic').onchange=()=>repoList()
$('queries').innerHTML=data.queries.map(r=>'<li>'+escapeHTML(r.query)+'　('+r.returned+' / '+r.reported+')</li>').join('')
repoList()
