/**
 * Conversations with a team in them, as the helper keeps them (`team/list`). A team is begun and spoken to from a
 * phone; this window shows who is in which conversation and how each stands, stops a member, and keeps the parts.
 * What a newer helper also says (`team.v2`: the rules of a room, what was asked and answered, what waits and what
 * was not started) is read where it is there and left out where it is not.
 */
export interface TeamRole {name:string;agent:string;model?:string|null;brief:string}
/** What a member was last started with: `by` is `user` (the reader, on a phone), `lead` or a member's name. */
export interface TeamAsk {id:string;by:string;text:string;at:number;intent:string|null;chain:string}
export interface TeamSaid {text:string;at:number}
export interface TeamQueued {id:string;by:string;text:string}
/** An ask that was not started because of a rule of the room or the bound on passing work on. */
export interface TeamHeld {id:string;by:string;to:string;text:string;reason:string;at:number}
/** A member the lead would have join (`team.v3`): it joins once someone lets it on a phone; here it can only be turned down. */
export interface TeamProposal {id:string;name:string;agent:string;agentName:string;model:string|null;brief:string;task:string|null;at:number}
export interface TeamRules {delegate:boolean;relay:boolean;conclude:boolean;depth:1|2|3}
export interface TeamMember extends TeamRole {agentName:string;store:string;thread:string;status:string;turn?:string|null;error?:string|null;waiting:number;
 asked:TeamAsk|null;said:TeamSaid|null;queued:TeamQueued[];startedAt:number|null;turns:number}
/** `rules` is null where the helper keeps none: such a room is not offered switches that would change nothing. */
export interface TeamRoom {id:string;lead:{store:string;thread:string;agent:string;name:string};cwd:string;title:string;members:TeamMember[];notice?:string|null;updatedAt:number;
 rules:TeamRules|null;held:TeamHeld[];proposed:TeamProposal[]}
export interface TeamTemplate {id:string;name:string;cwd?:string|null;roles:TeamRole[]}
export interface Teams {rooms:TeamRoom[];templates:TeamTemplate[];modelSelection?:boolean}
export interface TeamModel {model:string;displayName:string;isDefault:boolean}

const text=(value:unknown)=>typeof value==='string'?value:'';
const count=(value:unknown)=>typeof value==='number'&&Number.isFinite(value)&&value>0?value:0;
const record=(value:unknown)=>(value&&typeof value==='object'&&!Array.isArray(value)?value:null) as Record<string,unknown>|null;
const list=(value:unknown)=>Array.isArray(value)?value.flatMap(item=>{const read=record(item);return read?[read]:[]}):[];
function role(raw:Record<string,unknown>):TeamRole|null{
 const name=text(raw.name);
 return name?{name,agent:text(raw.agent)||'codex',model:text(raw.model)||null,brief:text(raw.brief)}:null;
}
function asked(value:unknown):TeamAsk|null{
 const raw=record(value);
 return raw&&(text(raw.text)||text(raw.by))?{id:text(raw.id),by:text(raw.by),text:text(raw.text),at:count(raw.at),intent:text(raw.intent)||null,chain:text(raw.chain)}:null;
}
function said(value:unknown):TeamSaid|null{
 const raw=record(value);
 return raw&&text(raw.text)?{text:text(raw.text),at:count(raw.at)}:null;
}
/** A rule the helper did not say is as it is in a room saved before there were rules: allowed, two steps deep. */
function rules(value:unknown):TeamRules|null{
 const raw=record(value);
 return raw?{delegate:raw.delegate!==false,relay:raw.relay!==false,conclude:raw.conclude!==false,depth:raw.depth===1||raw.depth===3?raw.depth:2}:null;
}
/** What the helper answered, with anything this window does not know left out rather than trusted. */
export function readTeams(value:unknown):Teams{
 const raw=record(value)??{};
 const rooms=list(raw.rooms).flatMap(room=>{
  const id=text(room.id),lead=record(room.lead)??{};
  if(!id)return [];
  const members=list(room.members).flatMap(member=>{
   const part=role(member);
   return part?[{...part,agentName:text(member.agentName)||part.agent,store:text(member.store),thread:text(member.thread),status:text(member.status)||'idle',
    turn:text(member.turn)||null,error:text(member.error)||null,waiting:typeof member.waiting==='number'?member.waiting:0,asked:asked(member.asked),said:said(member.said),
    queued:list(member.queued).flatMap(wait=>text(wait.id)?[{id:text(wait.id),by:text(wait.by),text:text(wait.text)}]:[]),startedAt:count(member.startedAt)||null,turns:count(member.turns)}]:[];
  });
  const held=list(room.held).flatMap(ask=>text(ask.id)&&text(ask.to)?[{id:text(ask.id),by:text(ask.by),to:text(ask.to),text:text(ask.text),reason:text(ask.reason),at:count(ask.at)}]:[]);
  const proposed=list(room.proposed).flatMap(one=>{
   const part=role(one);
   return part&&text(one.id)?[{id:text(one.id),name:part.name,agent:part.agent,agentName:text(one.agentName)||part.agent,model:part.model??null,brief:part.brief,
    task:text(one.task)||null,at:count(one.at)}]:[];
  });
  return [{id,lead:{store:text(lead.store),thread:text(lead.thread),agent:text(lead.agent)||'codex',name:text(lead.name)||'Codex'},cwd:text(room.cwd),title:text(room.title),
   members,notice:text(room.notice)||null,updatedAt:typeof room.updatedAt==='number'?room.updatedAt:0,rules:rules(room.rules),held,proposed}];
 });
 const templates=list(raw.templates).flatMap(template=>{
  const id=text(template.id);
  return id?[{id,name:text(template.name),cwd:text(template.cwd)||null,roles:list(template.roles).flatMap(part=>{const read=role(part);return read?[read]:[]})}]:[];
 });
 return raw.modelSelection===true?{rooms,templates,modelSelection:true}:{rooms,templates};
}
/** Only the chosen agent's catalog, never the lead's. */
export function readTeamModels(value:unknown,agent:string):TeamModel[]{
 const raw=record(value);
 if(raw?.agent!==agent||!Array.isArray(raw.data))throw new Error('模型目录读取失败');
 return list(raw.data).flatMap(row=>{
  const model=text(row.model);
  return model?[{model,displayName:text(row.displayName)||model,isDefault:row.isDefault===true}]:[];
 });
}
export function memberBusy(member:TeamMember){return ['starting','running','waiting'].includes(member.status)}
/** Why a member could not be started or did not finish, where the helper said. */
export function memberFailure(member:TeamMember){
 switch(member.error){
  case null:case undefined:case '':return '';
  case 'agent_not_installed':return `电脑上未安装 ${member.agentName}`;
  case 'agent_auth_required':return `${member.agentName} 还没有登录`;
  case 'agent_start_failed':case 'agent_adapter_missing':return `${member.agentName} 没有启动起来`;
  case 'runtime_offline':case 'runtime_unavailable':return `${member.agentName} 没有在运行`;
  case 'turn_failed':return '上一轮没有完成';
  default:return '没能开始';
 }
}
/** How a member stands, in a few words. One that waits is waiting on the phone: nothing is confirmed from here. */
export function memberStatus(member:TeamMember){
 const queued=member.waiting>0?` · 还有 ${member.waiting} 件在等`:'';
 switch(member.status){
  case 'starting':return '正在开始'+queued;
  case 'running':return '进行中'+queued;
  case 'waiting':return '等手机上确认'+queued;
  case 'failed':return memberFailure(member)||'没有启动';
  default:return member.thread?'空闲':'还没有被叫过';
 }
}
/** The rooms with something under way first, then the ones last touched. */
export function roomsByActivity(rooms:TeamRoom[]){
 return [...rooms].sort((a,b)=>Number(b.members.some(memberBusy))-Number(a.members.some(memberBusy))||b.updatedAt-a.updatedAt);
}
/** The folder a path ends in, which is what a project is called. */
export function folderName(path:string){return path.replace(/[\\/]+$/,'').split(/[\\/]/).pop()||path}
/** A room's members as the helper takes them back. */
export function roles(room:TeamRoom):TeamRole[]{return room.members.map(m=>({name:m.name,agent:m.agent,...(m.model?{model:m.model}:{}),brief:m.brief}))}
/** The same, with one member's part rewritten. */
export function withBrief(room:TeamRoom,member:string,brief:string):TeamRole[]{
 return roles(room).map(part=>part.name===member?{...part,brief:brief.trim()}:part);
}
/** Apply the choice to the latest roster, not to another agent that has since taken this name. */
export function withModel(room:TeamRoom,member:TeamMember,model:string|null):TeamRole[]{
 const parts=roles(room),part=parts.find(p=>p.name===member.name);
 if(!part||part.agent!==member.agent)throw new Error('小组成员已变更，请重新选择。');
 if(model)part.model=model;else delete part.model;
 return parts;
}
/** A room's rules with some of them changed. They go back whole, so nothing the room had is left to a default. */
export function withRules(room:TeamRoom,change:Partial<TeamRules>):TeamRules{return {delegate:true,relay:true,conclude:true,depth:2,...room.rules,...change}}
/** Who asked, as this window says it. The reader speaks from a phone, never from here. */
export function askedBy(by:string){return by==='user'?'手机':by==='lead'?'主持':by}
/** Why an ask was not started. */
export function heldReason(reason:string){
 switch(reason){
  case 'chain_limit':return '接力到上限';
  case 'relay_off':return '成员互叫已关闭';
  case 'delegate_off':return '主持派活已关闭';
  case 'queue_full':return '它排队的事满了';
  case 'start_failed':return '没能开始，要你再叫一次';
  case 'stopped':return '你停掉了它';
  default:return '没有开始';
 }
}
/** How long something has been going, as a clock reads: 0:07, 12:40, 1:02:07. */
export function elapsed(since:number,now:number){
 const seconds=Math.max(0,Math.floor((now-since)/1000)),hours=Math.floor(seconds/3600),two=(n:number)=>String(n).padStart(2,'0');
 return hours?`${hours}:${two(Math.floor(seconds%3600/60))}:${two(seconds%60)}`:`${Math.floor(seconds/60)}:${two(seconds%60)}`;
}
/** How long ago something was said, to the nearest thing worth saying. */
export function ago(at:number,now:number){
 const minutes=Math.floor(Math.max(0,now-at)/60000);
 return minutes<1?'刚刚':minutes<60?`${minutes} 分钟前`:minutes<1440?`${Math.floor(minutes/60)} 小时前`:`${Math.floor(minutes/1440)} 天前`;
}
/** The letter or two a drop is marked with: the first character of a name, or the initials of one written in Latin. */
export function initial(name:string){
 const words=name.trim().split(/[\s_.·-]+/).filter(Boolean),first=Array.from(words[0]??'');
 if(!first.length)return '?';
 if(first[0].charCodeAt(0)>127)return first[0];
 return (words.length>1?first[0]+Array.from(words[1])[0]:first.slice(0,2).join('')).toUpperCase();
}

/**
 * The pool at the head of a room: its lead and members as drops in a row. `fresh` was never called, `idle` has
 * worked and is free.
 */
export type DropState='lead'|'fresh'|'idle'|'atwork'|'waiting'|'failed';
export interface Drop {name:string;mark:string;state:DropState;x:number;r:number}
/** A drop on its way to a member with what it was asked: from another drop, or from above when a phone asked. */
export interface Pass {key:string;from:number|null;to:number;lift:number;loop:boolean}
export interface Pool {drops:Drop[];passes:Pass[];width:number;settled:boolean}
export function dropState(member:TeamMember):DropState{
 switch(member.status){
  case 'starting':case 'running':return 'atwork';
  case 'waiting':return 'waiting';
  case 'failed':return 'failed';
  default:return member.thread||member.turns?'idle':'fresh';
 }
}
/** Everyone who was called is done: nothing is under way and somebody has worked. */
export function poolSettled(room:TeamRoom){return !room.members.some(memberBusy)&&room.members.some(member=>dropState(member)==='idle')}
/** A room in a few words, for beside its pool. */
export function poolSummary(room:TeamRoom){
 const states=room.members.map(dropState),many=(state:DropState)=>states.filter(known=>known===state).length;
 const said=([[many('atwork'),'个在做'],[many('waiting'),'个等手机上确认'],[many('failed'),'个没有做成']] as const).flatMap(([n,what])=>n?[`${n} ${what}`]:[]);
 return said.length?said.join(' · '):poolSettled(room)?'都做完了':'还没有人开工';
}
const LEAD=24,MEMBER=20,EDGE=28,APART=14,JOINED=2,POOLED=-9,FRESH=12000;
/**
 * Where each drop lies, in the pool's own units. Drops stand apart; two at work side by side stand close enough to
 * join, and once everyone is done those that worked run into one another and into the lead. The width is that of
 * the drops standing apart, so the pool keeps its size while they move. A drop travels while its member is being
 * started, and for a moment after: the helper is on this computer, so its clock is this one.
 */
export function pool(room:TeamRoom,now:number):Pool{
 const settled=poolSettled(room),drops:Drop[]=[{name:room.lead.name,mark:initial(room.lead.name),state:'lead',x:EDGE+LEAD,r:LEAD}];
 for(const member of room.members){
  const state=dropState(member),before=drops[drops.length-1];
  const gap=settled&&state==='idle'&&(before.state==='idle'||before.state==='lead')?POOLED:state==='atwork'&&before.state==='atwork'?JOINED:APART;
  drops.push({name:member.name,mark:initial(member.name),state,x:before.x+before.r+gap+MEMBER,r:MEMBER});
 }
 const passes=room.members.flatMap((member,at):Pass[]=>{
  const ask=member.asked,to=drops[at+1];
  if(!ask||to.state!=='atwork'||!(member.status==='starting'||(ask.at>0&&now-ask.at<FRESH)))return [];
  const from=ask.by==='user'?null:ask.by==='lead'?drops[0]:drops.find((drop,index)=>index>0&&drop!==to&&drop.name===ask.by);
  if(from===undefined)return [];
  return [{key:`${member.name}:${ask.id}`,from:from?from.x:null,to:to.x,lift:from?Math.min(30,Math.round(14+Math.abs(to.x-from.x)/10)):0,loop:member.status==='starting'}];
 });
 return {drops,passes,width:EDGE*2+LEAD*2+room.members.length*(APART+MEMBER*2),settled};
}
