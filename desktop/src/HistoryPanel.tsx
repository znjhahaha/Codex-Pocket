import {useCallback,useEffect,useMemo,useRef,useState} from 'react';
import {invoke} from '@tauri-apps/api/core';
import {ArrowDownToLine,CheckCircle,ChatBubbleOutline,Search} from './PocketIcons';
import {Button,Section} from './ui';
import {ago,folderName} from './teams';
import {place,projects,readHistoryAgents,readHistoryPage,shown,source,spans,type HistoryAgent,type HistorySession,type HistorySpan} from './history';

function message(error:unknown,fallback:string){
 const said=error&&typeof error==='object'&&'message' in error?String((error as {message:unknown}).message):'';
 return said||fallback;
}

/**
 * The sessions other agents keep of their own on this computer, begun in their command line or anywhere else, to
 * bring into Pocket. They are narrowed by project, by how recent and by words, and as many as are chosen are brought in
 * one after another; each goes on in the same session it was in, from a phone or from the command line.
 */
export function HistoryPanel({disabled=false}:{disabled?:boolean}){
 const [agents,setAgents]=useState<HistoryAgent[]|null>(null),[agent,setAgent]=useState('');
 const [sessions,setSessions]=useState<HistorySession[]>([]),[next,setNext]=useState<string|null>(null);
 const [loading,setLoading]=useState(false),[error,setError]=useState('');
 const [chosen,setChosen]=useState<ReadonlySet<string>>(new Set()),[project,setProject]=useState<string|null>(null);
 const [span,setSpan]=useState<HistorySpan>('all'),[query,setQuery]=useState(''),[here,setHere]=useState(false);
 const [progress,setProgress]=useState<[number,number]|null>(null),[outcome,setOutcome]=useState<{brought:number;failed:string[]}|null>(null);
 const alive=useRef(true),asked=useRef(0);
 useEffect(()=>{alive.current=true;return()=>{alive.current=false}},[]);
 // Which agents there are is read once; Claude Code is the one looked through first where it is installed.
 useEffect(()=>{
  invoke('agent_history_agents').then(raw=>{
   if(!alive.current)return;
   const found=readHistoryAgents(raw);
   setAgents(found);setAgent(current=>current||(found.find(one=>one.id==='claude')??found[0])?.id||'');
  }).catch(e=>{if(alive.current){setAgents([]);setError(message(e,'无法读取这台电脑上的智能体，请检查电脑后台后重试。'))}});
 },[]);
 // A page asked for after another agent was chosen is the only one that counts.
 const read=useCallback(async(cursor:string|null)=>{
  if(!agent)return;
  const ask=++asked.current;
  setLoading(true);setError('');
  try{
   const page=readHistoryPage(await invoke('agent_history_list',{agent,cwd:null,cursor}));
   if(!alive.current||ask!==asked.current)return;
   setSessions(old=>cursor?[...old,...page.sessions.filter(one=>!old.some(known=>known.sessionId===one.sessionId))]:page.sessions);
   setNext(page.next);
  }catch(e){if(alive.current&&ask===asked.current)setError(message(e,'没能读到会话，请稍后再试。'))}
  finally{if(alive.current&&ask===asked.current)setLoading(false)}
 },[agent]);
 useEffect(()=>{setSessions([]);setNext(null);setChosen(new Set());setProject(null);setOutcome(null);void read(null)},[read]);
 // "Today" and the like are counted from when the sessions were read.
 const now=useMemo(()=>Date.now(),[sessions]);
 const folders=useMemo(()=>projects(sessions),[sessions]);
 const listed=useMemo(()=>shown(sessions,project,span,query,here,Math.floor(now/1000)),[sessions,project,span,query,here,now]);
 const choosable=listed.filter(one=>!one.threadId),batch=sessions.filter(one=>chosen.has(one.sessionId)&&!one.threadId);
 const all=choosable.length>0&&choosable.every(one=>chosen.has(one.sessionId));
 const importing=progress!==null,locked=disabled||importing;
 const toggle=(id:string)=>setChosen(old=>{const next=new Set(old);if(!next.delete(id))next.add(id);return next});
 const start=async()=>{
  if(!batch.length||importing)return;
  const brought:string[]=[],failed:string[]=[];
  setOutcome(null);
  for(const [index,session] of batch.entries()){
   if(!alive.current)return;
   setProgress([index,batch.length]);
   try{
    await invoke('agent_history_import',{agent,sessionId:session.sessionId,cwd:session.cwd,title:session.title||null,updatedAt:session.updatedAt>0?session.updatedAt:null});
    brought.push(session.sessionId);
   }catch(e){failed.push(message(e,'没有导入'))}
  }
  if(!alive.current)return;
  setProgress(null);setOutcome({brought:brought.length,failed});setChosen(new Set());
  await read(null);
 };
 const name=agents?.find(one=>one.id===agent)?.name||agent;
 return <>
  <p className="teams-note">在 {name||'智能体'} 自己的命令行里开过的会话，可以挑出来导入 Pocket，之后在手机上接着聊。导入后在 Pocket 和命令行都能接着聊，但别同时在两边聊。</p>
  {error&&<div className="notice error" role="alert"><span>{error}</span></div>}
  {agents!==null&&agents.length===0&&!error&&<Section title="历史会话"><div className="empty-devices"><ChatBubbleOutline size={27}/><strong>这台电脑上没有可导入的智能体</strong><span>装好 Claude Code 这类智能体后，它的会话会出现在这里。</span></div></Section>}
  {agents!==null&&agents.length>0&&<Section title={`${name} 的会话`} action={<span className="count">{sessions.length}{next&&'+'}</span>}>
   <div className="history-filters">
    {agents.length>1&&<div className="team-depth history-agents" role="group" aria-label="智能体">{agents.map(one=>
     <button key={one.id} aria-pressed={agent===one.id} className={agent===one.id?'selected':''} disabled={locked} onClick={()=>setAgent(one.id)}>{one.name}</button>)}</div>}
    <label className="history-search"><Search size={16}/><input type="search" value={query} placeholder="搜索标题或目录" aria-label="搜索标题或目录" onChange={e=>setQuery(e.target.value)}/></label>
    <div className="team-depth" role="group" aria-label="时间">{spans.map(([id,label])=>
     <button key={id} aria-pressed={span===id} className={span===id?'selected':''} onClick={()=>setSpan(id)}>{label}</button>)}</div>
    {folders.length>1&&<select className="history-project" aria-label="项目" value={project===null?'':place(project)} onChange={e=>setProject(folders.find(cwd=>place(cwd)===e.target.value)??null)}>
     <option value="">全部项目</option>
     {folders.map(cwd=><option key={place(cwd)} value={place(cwd)} title={cwd}>{folderName(cwd)}</option>)}
    </select>}
    <label className="history-toggle"><input type="checkbox" checked={here} onChange={e=>setHere(e.target.checked)}/>显示已在 Pocket 的</label>
   </div>
   <div className="history-select">
    <label><input type="checkbox" checked={all} disabled={locked||!choosable.length} onChange={e=>setChosen(old=>{
     const next=new Set(old);for(const one of choosable){if(e.target.checked)next.add(one.sessionId);else next.delete(one.sessionId)}return next})}/>全选</label>
    {batch.length>0&&<span className="subtle">已选 {batch.length} 个</span>}
   </div>
   <ul className="history-list" aria-busy={loading}>
    {listed.map(session=>{
     const said=source(session,here),label=session.title||'未命名会话';
     return <li key={session.sessionId} className={session.threadId?'here':''}>
      {session.threadId?<span className="history-here" aria-hidden="true"><CheckCircle size={18}/></span>
       :<input type="checkbox" aria-label={label} checked={chosen.has(session.sessionId)} disabled={locked} onChange={()=>toggle(session.sessionId)}/>}
      <div><strong className={session.title?'':'subtle'}>{label}</strong><small>{folderName(session.cwd)}{session.updatedAt>0&&` · ${ago(session.updatedAt*1000,now)}`}</small></div>
      {said&&<span className={`status ${session.threadId?'good':''}`}><i/>{said}</span>}
     </li>;
    })}
   </ul>
   {loading&&!sessions.length&&<p className="subtle history-note" role="status">正在读取 {name} 的会话…</p>}
   {!loading&&!error&&!sessions.length&&<p className="subtle history-note">{name} 还没有会话。</p>}
   {!loading&&sessions.length>0&&!listed.length&&<p className="subtle history-note">没有符合条件的会话。</p>}
   {next&&<div className="history-more"><Button disabled={loading||importing} onClick={()=>void read(next)}>{loading?'正在读取…':'加载更早的会话'}</Button></div>}
   <div className="history-actions">
    <div role="status">
     {progress&&<span>正在导入 {progress[0]+1}/{progress[1]}…</span>}
     {outcome&&outcome.brought>0&&<span className="history-brought">已导入 {outcome.brought} 个会话，手机的对话列表里能找到。</span>}
     {outcome&&outcome.failed.length>0&&<span className="history-failed">{outcome.failed.length} 个没有导入：{outcome.failed[0]}</span>}
    </div>
    <Button primary icon={ArrowDownToLine} disabled={locked||!batch.length} onClick={()=>void start()}>{batch.length?`导入 ${batch.length} 个会话`:'选择要导入的会话'}</Button>
   </div>
  </Section>}
 </>;
}
