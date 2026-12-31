/** A session another agent keeps of its own, as the computer lists it: where it already stands here, if anywhere. */
export interface HistorySession {sessionId:string;cwd:string;title:string;updatedAt:number;threadId:string|null;team:string|null;member:string|null}
/** One page of an agent's sessions, newest first, and where the next begins. */
export interface HistoryPage {sessions:HistorySession[];next:string|null}
/** An agent installed on this computer whose sessions can be looked through. */
export interface HistoryAgent {id:string;name:string}
export type HistorySpan='today'|'week'|'month'|'all';
/** How far back the sessions shown go: its name, and how many seconds that is (none for all of them). */
export const spans:readonly (readonly [HistorySpan,string,number|null])[]=[['today','今天',86400],['week','7 天',7*86400],['month','30 天',30*86400],['all','全部',null]];

const text=(value:unknown,most=4096)=>typeof value==='string'&&value.length<=most&&!/[\u0000-\u001f\u007f]/.test(value)?value:'';
/** A title on one line, at most 1024 characters: it is sent back as it is shown. */
export const title=(value:unknown)=>typeof value==='string'?value.replace(/[\u0000-\u001f\u007f\s]+/g,' ').trim().slice(0,1024).trim():'';
const rows=(raw:unknown)=>{
 const data=raw&&typeof raw==='object'?(raw as {data?:unknown}).data:undefined;
 return Array.isArray(data)?data.filter((row):row is Record<string,unknown>=>!!row&&typeof row==='object'):[];
};

export function readHistoryAgents(raw:unknown):HistoryAgent[]{
 const seen=new Set<string>();
 return rows(raw).flatMap(row=>{
  const id=text(row.id,32);
  if(!/^[a-z0-9-]+$/.test(id)||seen.has(id))return [];
  seen.add(id);
  return [{id,name:text(row.name,128).trim()||id}];
 });
}

export function readHistoryPage(raw:unknown):HistoryPage{
 const seen=new Set<string>();
 const sessions=rows(raw).flatMap(row=>{
  const sessionId=text(row.sessionId,256),cwd=text(row.cwd);
  if(!sessionId||!cwd||seen.has(sessionId))return [];
  seen.add(sessionId);
  const at=typeof row.updatedAt==='number'&&Number.isFinite(row.updatedAt)?Math.max(0,Math.floor(row.updatedAt)):0;
  const optional=(value:unknown,most:number)=>text(value,most)||null;
  return [{sessionId,cwd,title:title(row.title),updatedAt:at,threadId:optional(row.threadId,256),team:optional(row.team,200),member:optional(row.member,64)}];
 });
 const next=raw&&typeof raw==='object'?text((raw as {nextCursor?:unknown}).nextCursor)||null:null;
 return {sessions,next};
}

/** A folder as one name however it was spelled. */
export const place=(cwd:string)=>cwd.replace(/\\/g,'/').replace(/\/+$/,'').toLowerCase();

/**
 * The sessions the filters leave: of the project at `cwd` (any where none), changed within `span` of `now` (seconds),
 * whose title or folder holds `query`, and, unless `here` asks for them too, none that is a conversation here already.
 */
export function shown(all:HistorySession[],cwd:string|null,span:HistorySpan,query:string,here:boolean,now:number):HistorySession[]{
 const words=query.trim().toLowerCase(),reach=spans.find(([id])=>id===span)?.[2]??null,since=reach===null?null:now-reach;
 return all.filter(session=>(cwd===null||place(session.cwd)===place(cwd))&&(since===null||session.updatedAt>=since)&&(here||!session.threadId)&&
  (!words||session.title.toLowerCase().includes(words)||session.cwd.toLowerCase().includes(words))).sort((a,b)=>b.updatedAt-a.updatedAt);
}

/** The projects the sessions were in, the most used first, each by its folder as it was first spelled. */
export function projects(all:HistorySession[]):string[]{
 const groups=new Map<string,{cwd:string;count:number;latest:number}>();
 for(const session of all){
  const key=place(session.cwd),group=groups.get(key);
  if(group){group.count++;group.latest=Math.max(group.latest,session.updatedAt)}
  else groups.set(key,{cwd:session.cwd,count:1,latest:session.updatedAt});
 }
 return [...groups.values()].sort((a,b)=>b.count-a.count||b.latest-a.latest).map(group=>group.cwd);
}

/** Where a session already stands here, in a word; none for one not here yet unless the list shows both kinds. */
export function source(session:HistorySession,mixed:boolean):string|null{
 if(session.member)return `小组成员 ${session.member}`;
 if(session.team)return `小组「${session.team}」的主会话`;
 if(session.threadId)return '已在 Pocket';
 return mixed?'未导入':null;
}
