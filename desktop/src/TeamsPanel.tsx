import {useCallback,useEffect,useId,useRef,useState,type CSSProperties} from 'react';
import {invoke} from '@tauri-apps/api/core';
import {Check,ChevronRight,Close,DeleteOutline,Edit,StopCircle,Users} from './PocketIcons';
import {Button,Section,SettingRow,Status} from './ui';
import {ago,askedBy,dropState,elapsed,folderName,heldReason,initial,memberBusy,memberStatus,pool,poolSummary,readTeamModels,readTeams,roles,roomsByActivity,withBrief,withModel,withRules,type TeamMember,type TeamModel,type TeamRoom,type TeamRules,type Teams} from './teams';

function message(error:unknown,fallback:string){
 const said=error&&typeof error==='object'&&'message' in error?String((error as {message:unknown}).message):'';
 return said||fallback;
}
/** The rules of a room: what each is called, and what turning it off does. */
const switches=[
 ['delegate','主持可以派活','关掉后，主持在回答里 @ 成员不会直接开工，会留在「没有开始的请求」里。'],
 ['relay','成员可以互相叫','关掉后，成员在回答里 @ 别的成员不会直接开工，会留在「没有开始的请求」里。'],
 ['conclude','做完后主持汇总','主持叫的成员都做完后，主持看一遍他们做的，再告诉你结果。'],
] as const;

/** How long a member has been at what it is doing. It ticks by itself, so the page is not drawn again each second. */
function Elapsed({since}:{since:number}){
 const [now,setNow]=useState(Date.now());
 useEffect(()=>{const tick=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(tick)},[]);
 return <span className="team-clock" title="这一轮已经做了多久">{elapsed(since,now)}</span>;
}
/** What a member last said: a few lines, and the rest when asked for. Whether there is a rest depends on the width, so the page is asked. */
function Said({text,when}:{text:string;when:string}){
 const [open,setOpen]=useState(false),[long,setLong]=useState(false),words=useRef<HTMLParagraphElement>(null);
 useEffect(()=>{
  const lines=words.current;
  if(!lines||open||typeof ResizeObserver==='undefined')return;
  const watch=new ResizeObserver(()=>setLong(lines.scrollHeight>lines.clientHeight+1));
  watch.observe(lines);
  return()=>watch.disconnect();
 },[open,text]);
 return <dd><p ref={words} className={open?'':'team-clamp'}>{text}</p>{(when||long)&&<small>{when}{long&&<button className="team-more" aria-expanded={open} onClick={()=>setOpen(!open)}>{open?'收起':'展开'}</button>}</small>}</dd>;
}
/** Mounted only while the choices are open. A different member or thread gets a fresh catalog. */
function ModelChoices({roomId,member,locked,pick}:{roomId:string;member:TeamMember;locked:boolean;pick:(model:string|null)=>void}){
 const {name,agent,model}=member;
 const [choices,setChoices]=useState<TeamModel[]|null>(null),[attempt,retry]=useState(0),[failed,setFailed]=useState(false);
 useEffect(()=>{
  let current=true;
  invoke('team_models',{roomId,member:name,agent}).then(value=>readTeamModels(value,agent))
   .then(rows=>{if(current)setChoices(rows)}).catch(()=>{if(current)setFailed(true)});
  return()=>{current=false};
 },[roomId,name,agent,attempt]);
 const option=(id:string|null,label:string,note?:string)=>{
  const chosen=id===(model??null);
  return <button key={id===null?'follow':'id:'+id} disabled={locked} aria-pressed={chosen} onClick={()=>pick(id)}>
   <span>{label}{note&&<small>{note}</small>}</span>{chosen&&<Check size={16}/>}
  </button>;
 };
 return <div className="team-model-options" role="group" aria-label={name+' 的对话模型'}>
  {option(null,member.thread?'跟随对话':'默认模型',member.thread?'沿用这条对话的模型，不再指定':undefined)}
  {failed||choices?.length===0?<p role="status">{failed?'暂时读不到模型，可在手机上选择。':'没有可选模型。'} <button className="team-more" disabled={locked} onClick={()=>{setFailed(false);setChoices(null);retry(attempt+1)}}>重新读取</button></p>
   :choices===null?<p role="status">正在读取模型…</p>:<>
    {model&&!choices.some(row=>row.model===model)&&<p>当前型号不在列表里</p>}
    {choices.map(row=>option(row.model,row.displayName,[row.model!==row.displayName&&row.model,row.isDefault&&'默认'].filter(Boolean).join(' · ')))}
   </>}
 </div>;
}
function MemberModel({roomId,member,locked,save}:{roomId:string;member:TeamMember;locked:boolean;save:(model:string|null)=>void}){
 const [open,setOpen]=useState(false),toggle=useRef<HTMLButtonElement>(null);
 const close=()=>{setOpen(false);toggle.current?.focus()};
 const label=member.model||(member.thread?'跟随对话':'默认模型');
 return <div><dt>模型</dt><dd onKeyDown={event=>{if(open&&event.key==='Escape'){event.stopPropagation();close()}}}>
  <button className="team-model" ref={toggle} disabled={locked} aria-label={'对话模型：'+label} aria-expanded={open} onClick={()=>setOpen(!open)}>{label}<ChevronRight size={14}/></button>
  {open&&<><small>{member.agentName}{(member.thread||memberBusy(member))&&' · 下一轮生效'}</small>
   <ModelChoices roomId={roomId} member={member} locked={locked} pick={model=>{close();if(model!==(member.model??null))save(model)}}/>
  </>}
 </dd></div>;
}
const han=(mark:string)=>mark.charCodeAt(0)>127?'han':'';
const place=(x:number,index=0)=>({'--x':`${x}px`,'--d':`${-index*.9}s`,'--s':`${-(index%2)*2}s`}) as CSSProperties;
/**
 * The pool at the head of a room. Two layers over the same places: the drops, drawn through a filter that runs
 * neighbours into one another (a blur, then a threshold on what the blur left of the alpha), and above it what has
 * to stay sharp, the mark on each drop and the light on it. How it moves is in management.css.
 */
function Pool({room,now}:{room:TeamRoom;now:number}){
 const goo=`team-goo-${useId().replace(/\W/g,'')}`,{drops,passes,width,settled}=pool(room,now);
 const said=[`主持 ${room.lead.name}`,...room.members.map(member=>`${member.name} ${memberStatus(member)}`)].join('，');
 return <div className={`team-pool${settled?' settled':''}`}>
  <svg width={width} height={88} viewBox={`0 0 ${width} 88`} role="img" aria-label={said}>
   <filter id={goo} filterUnits="userSpaceOnUse" x={0} y={-24} width={width} height={136} colorInterpolationFilters="sRGB">
    <feGaussianBlur in="SourceGraphic" stdDeviation={6}/><feColorMatrix values="1 0 0 0 0 0 1 0 0 0 0 0 1 0 0 0 0 0 20 -8"/><feGaussianBlur stdDeviation={.4}/>
   </filter>
   <g className="team-ground">{drops.map((drop,i)=><ellipse key={i?drop.name:'/'} rx={drop.r*.82} ry={3} style={place(drop.x)}/>)}</g>
   <g filter={`url(#${goo})`}>
    {drops.map((drop,i)=><g key={i?drop.name:'/'} className={`team-drop ${drop.state}`} style={place(drop.x,i)}><g className="team-sway">
     <circle className="team-body" r={drop.r}/>
     {drop.state==='atwork'&&<><circle className="team-lobe a" r={12}/><circle className="team-lobe b" r={9}/></>}
    </g></g>)}
    {passes.map(pass=><g key={pass.key} className={`team-pass${pass.from===null?' fall':''}${pass.loop?' loop':''}`}
     style={{'--from':`${pass.from??pass.to}px`,'--to':`${pass.to}px`,'--lift':`${pass.lift}px`} as CSSProperties}><circle r={6.5}/></g>)}
   </g>
   <g className="team-marks">{drops.map((drop,i)=><g key={i?drop.name:'/'} className={`team-drop ${drop.state}`} style={place(drop.x,i)}><g className="team-sway">
    <title>{i?drop.name:`主持 ${drop.name}`}</title>
    {drop.state==='waiting'&&<circle className="team-ring" r={drop.r+2}/>}
    <ellipse className="team-shine" cx={-drop.r*.36} cy={-drop.r*.46} rx={drop.r*.3} ry={drop.r*.17} transform={`rotate(-32 ${-drop.r*.36} ${-drop.r*.46})`}/>
    <text className={han(drop.mark)}>{drop.mark}</text>
   </g></g>)}</g>
  </svg>
  <p>{poolSummary(room)}</p>
 </div>;
}

/**
 * The teams of this computer's conversations. A team is seated and spoken to on a phone: here each member is seen at
 * its work and can be stopped, a member's part and a room's rules are rewritten, what waits for a member or was not
 * started is put aside, and the teams kept to be used again are tidied. There is nowhere on this page to write to a
 * member, and nothing here starts one.
 */
export function TeamsPanel({disabled=false}:{disabled?:boolean}){
 const [data,setData]=useState<Teams|null>(null),[error,setError]=useState(''),[working,setWorking]=useState(false),[now,setNow]=useState(Date.now());
 const [editing,setEditing]=useState<{room:string;member:string;brief:string}|null>(null);
 // A rule shows as it was set while the helper is being told, not a moment later.
 const [draft,setDraft]=useState<{room:string;rules:TeamRules}|null>(null);
 const alive=useRef(true),reading=useRef<Promise<void>|null>(null),busy=useRef(false);
 // A reading begun before a change may not show it: one asked for after a change waits for that one and reads again.
 const refresh=useCallback((changed=false):Promise<void>=>{
  if(reading.current)return changed?reading.current.then(()=>refresh(true)):reading.current;
  const pending=(async()=>{
   try{const next=readTeams(await invoke('teams'));if(alive.current){setData(next);setNow(Date.now());setError('')}}
   catch(e){if(alive.current)setError(message(e,'无法读取小组，请检查电脑后台后重试。'))}
  })().finally(()=>{reading.current=null});
  return reading.current=pending;
 },[]);
 useEffect(()=>{alive.current=true;void refresh();const poll=setInterval(()=>void refresh(),4000);return()=>{alive.current=false;clearInterval(poll)}},[refresh]);
 const run=async(what:()=>Promise<unknown>,fallback:string)=>{
  if(busy.current)return;
  busy.current=true;setWorking(true);setError('');
  try{await what();await refresh(true)}catch(e){if(alive.current)setError(message(e,fallback))}
  finally{busy.current=false;if(alive.current)setWorking(false)}
 };
 // The members go back whole with a part or a rule, so they are read again first: one seated on a phone a moment ago stays.
 const latest=async(room:TeamRoom)=>{
  const found=readTeams(await invoke('teams')).rooms.find(known=>known.id===room.id);
  if(!found)throw new Error('这个小组已经不在了。');
  return found;
 };
 const stop=(room:TeamRoom,member?:string)=>void run(()=>invoke('team_stop',{roomId:room.id,member:member??null}),'没能停下来，请稍后再试。');
 const saveBrief=(room:TeamRoom)=>{
  if(!editing)return;
  const next=editing;
  void run(async()=>{await invoke('team_members',{roomId:room.id,members:withBrief(await latest(room),next.member,next.brief)});if(alive.current)setEditing(null)},'分工没有保存，请稍后再试。');
 };
 const saveModel=(room:TeamRoom,member:TeamMember,model:string|null)=>void run(async()=>{
  const parts=withModel(await latest(room),member,model);
  await invoke('team_members',{roomId:room.id,members:parts});
 },'对话模型没有保存，请稍后再试。');
 const rule=(room:TeamRoom,change:Partial<TeamRules>)=>{
  // A change already on its way keeps the control as it is, rather than flashing to the new value and back.
  if(busy.current)return;
  setDraft({room:room.id,rules:withRules(room,change)});
  void run(async()=>{const found=await latest(room);await invoke('team_members',{roomId:room.id,members:roles(found),rules:withRules(found,change)})},'规则没有保存，请稍后再试。')
   .finally(()=>{if(alive.current)setDraft(null)});
 };
 const unqueue=(room:TeamRoom,member:string,id?:string)=>void run(()=>invoke('team_unqueue',{roomId:room.id,member,id:id??null}),'没能拿掉，请稍后再试。');
 const putAside=(room:TeamRoom,id?:string)=>void run(()=>invoke('team_held_forget',{roomId:room.id,id:id??null}),'没能放下，请稍后再试。');
 const turnDown=(room:TeamRoom,id:string)=>void run(()=>invoke('team_proposal_decline',{roomId:room.id,id}),'没能拒绝，请稍后再试。');
 const forget=(id:string)=>void run(()=>invoke('team_template_delete',{id}),'没能删除，请稍后再试。');
 const locked=disabled||working;
 const rooms=roomsByActivity(data?.rooms??[]),templates=data?.templates??[];
 const card=(room:TeamRoom)=>{
  const title=room.title||'未命名对话',atWork=room.members.filter(memberBusy),rules=draft?.room===room.id?draft.rules:room.rules;
  return <article className="section team-room" key={room.id} aria-label={title}>
   <header><div><strong>{title}</strong><small>{folderName(room.cwd)} · 主持 {room.lead.name}</small></div>
    {atWork.length>1&&<Button icon={StopCircle} disabled={locked} onClick={()=>stop(room)}>全部停止</Button>}</header>
   <Pool room={room} now={now}/>
   <ul className="team-members">{room.members.map(member=>{
    const open=editing?.room===room.id&&editing.member===member.name,state=dropState(member),active=memberBusy(member),ask=member.asked;
    return <li className={`team-member ${state}`} key={member.name} aria-label={member.name}>
     <span className={`team-dot ${han(initial(member.name))}`} aria-hidden="true">{initial(member.name)}</span>
     <div className="team-lane">
      <div className="team-who"><strong>{member.name}</strong><small>{member.agentName}{member.turns>0&&` · 做完 ${member.turns} 轮`}</small>
       <Status good={state==='atwork'}>{memberStatus(member)}</Status>{active&&member.startedAt&&<Elapsed since={member.startedAt}/>}</div>
      <dl className="team-facts">
       {ask?.text&&<div className={active?'now':'past'}><dt>{active?'正在做':'上次做'}</dt>
        <dd><p className={active?'':'team-clamp'}>{ask.text}</p><small>{askedBy(ask.by)} 叫的{ask.intent==='review'&&' · 评审'}{!active&&ask.at>0&&` · ${ago(ask.at,now)}`}</small></dd></div>}
       {member.said&&<div className="said"><dt>上次说</dt><Said text={member.said.text} when={member.said.at>0?ago(member.said.at,now):''}/></div>}
       {member.queued.length>0&&<div><dt>在等</dt><dd><ul className="team-queue">{member.queued.map((wait,at)=><li key={`${wait.id}:${at}`}>
         <span><b>{askedBy(wait.by)}</b>{wait.text}</span>
         <button className="team-x" aria-label="不用做了" title="不用做了" disabled={locked} onClick={()=>unqueue(room,member.name,wait.id)}><Close size={14}/></button>
        </li>)}</ul>
        {member.queued.length>1&&<button className="team-more" disabled={locked} onClick={()=>unqueue(room,member.name)}>都不用做了</button>}</dd></div>}
       {data?.modelSelection?<MemberModel key={JSON.stringify([member.agent,member.store,member.thread])} roomId={room.id} member={member} locked={locked} save={model=>saveModel(room,member,model)}/>
        :member.model&&<div><dt>模型</dt><dd><p>{member.model}</p></dd></div>}
       <div className="part"><dt>分工</dt>{open?<dd className="team-brief-edit">
         <textarea aria-label={`${member.name} 的分工`} value={editing.brief} maxLength={2000} rows={3} onChange={e=>setEditing({...editing,brief:e.target.value})}/>
         <div><Button primary disabled={locked} onClick={()=>saveBrief(room)}>保存</Button><Button disabled={working} onClick={()=>setEditing(null)}>取消</Button></div>
        </dd>:<dd><p className="team-brief">{member.brief||'没有写分工'}</p></dd>}</div>
      </dl>
     </div>
     {!open&&<div className="team-actions">
      {active&&<Button icon={StopCircle} disabled={locked} onClick={()=>stop(room,member.name)}>停止</Button>}
      <Button icon={Edit} disabled={locked} onClick={()=>setEditing({room:room.id,member:member.name,brief:member.brief})}>改分工</Button>
     </div>}
    </li>;
   })}</ul>
   {room.proposed.length>0&&<div className="team-held team-proposed" role="group" aria-label="主持提议加入的成员">
    <h3>主持提议加入<span className="count">{room.proposed.length}</span></h3>
    <ul>{room.proposed.map(one=><li key={one.id}>
     <p><b>{one.name}</b>（{one.agentName}{one.model&&` · ${one.model}`}）{one.brief&&`：${one.brief}`}</p>
     <small>{one.task?`加入后先做：${one.task}`:'加入后不派活'}{one.at>0&&` · ${ago(one.at,now)}`}</small>
     <Button disabled={locked} onClick={()=>turnDown(room,one.id)}>不要</Button>
    </li>)}</ul>
    <p className="team-notice">让它加入要在手机上确认；这里只能拒绝。</p>
   </div>}
   {room.held.length>0&&<div className="team-held" role="group" aria-label="没有开始的请求">
    <h3>没有开始的请求<span className="count">{room.held.length}</span>{room.held.length>1&&<button className="team-more" disabled={locked} onClick={()=>putAside(room)}>都不用了</button>}</h3>
    <ul>{room.held.map(ask=><li key={ask.id}>
     <p><b>{askedBy(ask.by)}</b> 想让 <b>{ask.to}</b>{ask.text&&`：${ask.text}`}</p>
     <small>{heldReason(ask.reason)}{ask.at>0&&` · ${ago(ask.at,now)}`}</small>
     <Button disabled={locked} onClick={()=>putAside(room,ask.id)}>不用了</Button>
    </li>)}</ul>
    <p className="team-notice">要不要开始，在手机上定；这里只能把它放下。</p>
   </div>}
   {room.notice==='chain_limit'&&!room.held.some(ask=>ask.reason==='chain_limit')&&<p className="team-notice">成员之间的接力到了上限，接下来叫谁要在手机上定。</p>}
   {rules&&<div className="team-rules" role="group" aria-label="小组规则">
    {switches.map(([key,label,hint])=><label className="team-rule" key={key} title={hint}>
     <button className={`switch ${rules[key]?'on':''}`} role="switch" aria-checked={rules[key]} disabled={locked} onClick={()=>rule(room,{[key]:!rules[key]})}><span/></button>{label}</label>)}
    <div className="team-rule" title="从你说的一句话起，活最多往下传几层；再往下的会留在「没有开始的请求」里。"><span>接力层数</span>
     <div className="team-depth" role="group" aria-label="接力层数">{([1,2,3] as const).map(depth=>
      <button key={depth} aria-pressed={rules.depth===depth} className={rules.depth===depth?'selected':''} disabled={locked} onClick={()=>rule(room,{depth})}>{depth}</button>)}</div></div>
   </div>}
  </article>;
 };
 return <>
  <p className="teams-note">小组在手机上发起：打开一条对话，从菜单里选「小组」加成员，发消息时用 @ 叫谁，谁就开工。这里可以看每个成员在做什么、让它停下、改它的分工{data?.modelSelection&&'和对话模型'}，也能调整小组规则。</p>
  {error&&<div className="notice error" role="alert"><span>{error}</span></div>}
  {rooms.length?<div className="team-rooms"><div className="team-heading"><h2>对话里的小组</h2><span className="count">{rooms.length}</span></div>{rooms.map(card)}</div>
   :<Section title="对话里的小组" action={<span className="count">0</span>}>
    <div className="empty-devices"><Users size={27}/><strong>{data?'还没有小组':'正在读取'}</strong>{data&&<span>在手机上打开一条对话，从菜单里选「小组」。</span>}</div>
   </Section>}
  <Section title="常用小组" action={<span className="count">{templates.length}</span>}>
   <div className="settings-list">{templates.length?templates.map(template=><SettingRow key={template.id} icon={Users} title={template.name||'未命名'}
     description={template.roles.map(part=>part.name).join('、')+(template.cwd?` · ${folderName(template.cwd)}`:'')}>
     <Button icon={DeleteOutline} disabled={locked} onClick={()=>forget(template.id)}>删除</Button>
    </SettingRow>):<p className="subtle teams-empty">在手机的小组面板里点「存为常用小组」，它就会出现在这里。</p>}</div>
  </Section>
 </>;
}
