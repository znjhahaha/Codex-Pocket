import {useCallback,useEffect,useRef,useState} from 'react';
import {invoke} from '@tauri-apps/api/core';
import {DeleteOutline,Edit,StopCircle,Users} from './PocketIcons';
import {Button,Section,SettingRow,Status} from './ui';
import {folderName,memberBusy,memberStatus,readTeams,roomsByActivity,withBrief,type TeamRoom,type Teams} from './teams';

function message(error:unknown,fallback:string){
 const said=error&&typeof error==='object'&&'message' in error?String((error as {message:unknown}).message):'';
 return said||fallback;
}

/**
 * The teams of this computer's conversations. A team is seated and spoken to on a phone: here each member is seen at
 * its work and can be stopped, a member's part is rewritten, and the teams kept to be used again are tidied. There is
 * nowhere on this page to write to a member.
 */
export function TeamsPanel({disabled=false}:{disabled?:boolean}){
 const [data,setData]=useState<Teams|null>(null),[error,setError]=useState(''),[working,setWorking]=useState(false);
 const [editing,setEditing]=useState<{room:string;member:string;brief:string}|null>(null);
 const alive=useRef(true),reading=useRef(false);
 const refresh=useCallback(async()=>{
  if(reading.current)return;
  reading.current=true;
  try{const next=readTeams(await invoke('teams'));if(alive.current){setData(next);setError('')}}
  catch(e){if(alive.current)setError(message(e,'无法读取小组，请检查电脑后台后重试。'))}
  finally{reading.current=false}
 },[]);
 useEffect(()=>{alive.current=true;void refresh();const poll=setInterval(()=>void refresh(),4000);return()=>{alive.current=false;clearInterval(poll)}},[refresh]);
 const run=async(what:()=>Promise<unknown>,fallback:string)=>{
  if(working)return;
  setWorking(true);setError('');
  try{await what();await refresh()}catch(e){if(alive.current)setError(message(e,fallback))}
  finally{if(alive.current)setWorking(false)}
 };
 const stop=(room:TeamRoom,member?:string)=>void run(()=>invoke('team_stop',{roomId:room.id,member:member??null}),'没能停下来，请稍后再试。');
 const saveBrief=(room:TeamRoom)=>{
  if(!editing)return;
  const next=editing;
  void run(async()=>{await invoke('team_members',{roomId:room.id,members:withBrief(room,next.member,next.brief)});if(alive.current)setEditing(null)},'分工没有保存，请稍后再试。');
 };
 const forget=(id:string)=>void run(()=>invoke('team_template_delete',{id}),'没能删除，请稍后再试。');
 const locked=disabled||working;
 const rooms=roomsByActivity(data?.rooms??[]),templates=data?.templates??[];
 return <>
  <p className="teams-note">小组在手机上发起：打开一条对话，从菜单里选「小组」加成员，发消息时用 @ 叫谁，谁就开工。这里可以看每个成员在做什么、让它停下、改它的分工。</p>
  {error&&<div className="notice error" role="alert"><span>{error}</span></div>}
  <Section title="对话里的小组" action={<span className="count">{rooms.length}</span>}>
   {rooms.length?<div className="team-rooms">{rooms.map(room=>{
    const busy=room.members.filter(memberBusy);
    return <article className="team-room" key={room.id} aria-label={room.title||'未命名对话'}>
     <header><div><strong>{room.title||'未命名对话'}</strong><small>{folderName(room.cwd)} · 主持 {room.lead.name}</small></div>
      {busy.length>1&&<Button icon={StopCircle} disabled={locked} onClick={()=>stop(room)}>全部停止</Button>}</header>
     <ul className="team-members">{room.members.map(member=>{
      const open=editing?.room===room.id&&editing.member===member.name;
      return <li className={`team-member ${member.status}`} key={member.name}>
       <div className="team-who"><strong>{member.name}</strong><small>{member.agentName}</small><Status good={member.status==='running'||member.status==='starting'}>{memberStatus(member)}</Status></div>
       {open?<div className="team-brief-edit">
         <textarea aria-label={`${member.name} 的分工`} value={editing.brief} maxLength={2000} rows={3} onChange={e=>setEditing({...editing,brief:e.target.value})}/>
         <div><Button primary disabled={locked} onClick={()=>saveBrief(room)}>保存</Button><Button disabled={working} onClick={()=>setEditing(null)}>取消</Button></div>
        </div>:<p className="team-brief">{member.brief||'没有写分工'}</p>}
       {!open&&<div className="team-actions">
        {memberBusy(member)&&<Button icon={StopCircle} disabled={locked} onClick={()=>stop(room,member.name)}>停止</Button>}
        <Button icon={Edit} disabled={locked} onClick={()=>setEditing({room:room.id,member:member.name,brief:member.brief})}>改分工</Button>
       </div>}
      </li>;
     })}</ul>
     {room.notice==='chain_limit'&&<p className="team-notice">成员之间已经接力了两层，接下来叫谁要在手机上定。</p>}
    </article>;
   })}</div>:<div className="empty-devices"><Users size={27}/><strong>{data?'还没有小组':'正在读取'}</strong>{data&&<span>在手机上打开一条对话，从菜单里选「小组」。</span>}</div>}
  </Section>
  <Section title="常用小组" action={<span className="count">{templates.length}</span>}>
   <div className="settings-list">{templates.length?templates.map(template=><SettingRow key={template.id} icon={Users} title={template.name||'未命名'}
     description={template.roles.map(part=>part.name).join('、')+(template.cwd?` · ${folderName(template.cwd)}`:'')}>
     <Button icon={DeleteOutline} disabled={locked} onClick={()=>forget(template.id)}>删除</Button>
    </SettingRow>):<p className="subtle teams-empty">在手机的小组面板里点「存为常用小组」，它就会出现在这里。</p>}</div>
  </Section>
 </>;
}
