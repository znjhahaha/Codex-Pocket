/**
 * Conversations with a team in them, as the helper keeps them (`team/list`). A team is begun and spoken to from a
 * phone; this window shows who is in which conversation and how each stands, stops a member, and keeps the parts.
 */
export interface TeamRole {name:string;agent:string;model?:string|null;brief:string}
export interface TeamMember extends TeamRole {agentName:string;store:string;thread:string;status:string;turn?:string|null;error?:string|null;waiting:number}
export interface TeamRoom {id:string;lead:{store:string;thread:string;agent:string;name:string};cwd:string;title:string;members:TeamMember[];notice?:string|null;updatedAt:number}
export interface TeamTemplate {id:string;name:string;cwd?:string|null;roles:TeamRole[]}
export interface Teams {rooms:TeamRoom[];templates:TeamTemplate[]}

const text=(value:unknown)=>typeof value==='string'?value:'';
const list=(value:unknown)=>Array.isArray(value)?value as Record<string,unknown>[]:[];
function role(raw:Record<string,unknown>):TeamRole|null{
 const name=text(raw.name);
 return name?{name,agent:text(raw.agent)||'codex',model:text(raw.model)||null,brief:text(raw.brief)}:null;
}
/** What the helper answered, with anything this window does not know left out rather than trusted. */
export function readTeams(value:unknown):Teams{
 const raw=(value&&typeof value==='object'?value:{}) as Record<string,unknown>;
 const rooms=list(raw.rooms).flatMap(room=>{
  const id=text(room.id),lead=(room.lead&&typeof room.lead==='object'?room.lead:{}) as Record<string,unknown>;
  if(!id)return [];
  const members=list(room.members).flatMap(member=>{
   const part=role(member);
   return part?[{...part,agentName:text(member.agentName)||part.agent,store:text(member.store),thread:text(member.thread),status:text(member.status)||'idle',
    turn:text(member.turn)||null,error:text(member.error)||null,waiting:typeof member.waiting==='number'?member.waiting:0}]:[];
  });
  return [{id,lead:{store:text(lead.store),thread:text(lead.thread),agent:text(lead.agent)||'codex',name:text(lead.name)||'Codex'},cwd:text(room.cwd),title:text(room.title),
   members,notice:text(room.notice)||null,updatedAt:typeof room.updatedAt==='number'?room.updatedAt:0}];
 });
 const templates=list(raw.templates).flatMap(template=>{
  const id=text(template.id);
  return id?[{id,name:text(template.name),cwd:text(template.cwd)||null,roles:list(template.roles).flatMap(part=>{const read=role(part);return read?[read]:[]})}]:[];
 });
 return {rooms,templates};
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
/** A room's members as the helper takes them back, with one member's part rewritten. */
export function withBrief(room:TeamRoom,member:string,brief:string):TeamRole[]{
 return room.members.map(m=>({name:m.name,agent:m.agent,...(m.model?{model:m.model}:{}),brief:m.name===member?brief.trim():m.brief}));
}
