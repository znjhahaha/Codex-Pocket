import {describe,expect,it} from 'vitest';
import {ago,askedBy,dropState,elapsed,folderName,heldReason,initial,memberBusy,memberFailure,memberStatus,pool,poolSettled,poolSummary,readTeamModels,readTeams,roles,roomsByActivity,withBrief,withModel,withRules,type TeamMember,type TeamRoom} from './teams';

const member=(over:Partial<TeamMember>={}):TeamMember=>({name:'前端',agent:'claude',agentName:'Claude Code',model:null,brief:'只改 web/',store:'s',thread:'t',status:'idle',turn:null,error:null,waiting:0,asked:null,said:null,queued:[],startedAt:null,turns:0,...over});
const room=(id:string,members:TeamMember[],updatedAt=1):TeamRoom=>({id,lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:\\work\\shop',title:'修复登录页',members,notice:null,updatedAt,rules:null,held:[],proposed:[]});

describe('teams as the helper keeps them',()=>{
 it('reads rooms and kept teams, leaving out what has no identity',()=>{
  const read=readTeams({rooms:[{id:'r1',lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:/work',title:'修复登录页',updatedAt:9,notice:'chain_limit',
   members:[{name:'前端',agent:'claude',agentName:'Claude Code',brief:'只改 web/',store:'s',thread:'t',status:'running',turn:'t1',waiting:2},{agent:'codex'},{name:'后端'}]},{title:'no id'}],
   templates:[{id:'t1',name:'全栈',cwd:'D:/work',roles:[{name:'前端',agent:'claude',brief:''},{brief:'nameless'}]},{name:'no id'}]});
  expect(read.rooms).toHaveLength(1);
  expect(read.rooms[0].members.map(m=>[m.name,m.agent,m.status,m.waiting])).toEqual([['前端','claude','running',2],['后端','codex','idle',0]]);
  expect(read.rooms[0].notice).toBe('chain_limit');
  expect(read.templates).toEqual([{id:'t1',name:'全栈',cwd:'D:/work',roles:[{name:'前端',agent:'claude',model:null,brief:''}]}]);
  expect(readTeams(null)).toEqual({rooms:[],templates:[]});
  expect(readTeams({rooms:'x',templates:7})).toEqual({rooms:[],templates:[]});
 });
 it('reads only a matching model catalog when the helper offers model selection',()=>{
  expect(readTeams({modelSelection:true}).modelSelection).toBe(true);
  expect(readTeams({modelSelection:'true'}).modelSelection).toBeUndefined();
  const raw={agent:'claude',data:[null,{}, {model:'opus',displayName:'Opus',isDefault:true},{model:'sonnet'}]};
  expect(readTeamModels(raw,'claude')).toEqual([{model:'opus',displayName:'Opus',isDefault:true},{model:'sonnet',displayName:'sonnet',isDefault:false}]);
  expect(()=>readTeamModels(raw,'codex')).toThrow();
  expect(()=>readTeamModels({agent:'claude'},'claude')).toThrow();
 });
 it('changes the model on the latest roster without renaming, reverting or replacing anyone',()=>{
  const latest=room('r',[member({brief:'新分工'}),member({name:'后端',model:'keep'})]);
  expect(withModel(latest,member(),'opus')).toEqual([{name:'前端',agent:'claude',model:'opus',brief:'新分工'},{name:'后端',agent:'claude',model:'keep',brief:'只改 web/'}]);
  expect(withModel(latest,latest.members[1],null)[1]).not.toHaveProperty('model');
  expect(latest.members[1].model).toBe('keep');
  expect(()=>withModel(latest,member({agent:'codex'}),'wrong')).toThrow();
  expect(()=>withModel(latest,member({name:'测试'}),'wrong')).toThrow();
 });
 it('says how a member stands, and that what it waits for is confirmed on the phone',()=>{
  expect(memberStatus(member())).toBe('空闲');
  expect(memberStatus(member({thread:''}))).toBe('还没有被叫过');
  expect(memberStatus(member({status:'running',waiting:2}))).toBe('进行中 · 还有 2 件在等');
  expect(memberStatus(member({status:'waiting'}))).toBe('等手机上确认');
  expect(memberStatus(member({status:'failed',error:'agent_auth_required'}))).toBe('Claude Code 还没有登录');
  expect(memberStatus(member({status:'failed'}))).toBe('没有启动');
  expect(memberFailure(member({error:'agent_not_installed'}))).toBe('电脑上未安装 Claude Code');
  expect(memberFailure(member({error:'something_new'}))).toBe('没能开始');
  expect(['idle','starting','running','waiting','failed'].map(status=>memberBusy(member({status})))).toEqual([false,true,true,true,false]);
 });
 it('puts rooms with work under way first, and rewrites one part without touching the rest',()=>{
  const rooms=[room('quiet-new',[member()],9),room('busy-old',[member({status:'running'})],1),room('quiet-old',[member()],3)];
  expect(roomsByActivity(rooms).map(r=>r.id)).toEqual(['busy-old','quiet-new','quiet-old']);
  expect(rooms.map(r=>r.id)).toEqual(['quiet-new','busy-old','quiet-old']);
  const team=room('r',[member(),member({name:'后端',agent:'codex',agentName:'Codex',model:'gpt-x',brief:'api/'})]);
  expect(withBrief(team,'前端','  只改 web/src  ')).toEqual([{name:'前端',agent:'claude',brief:'只改 web/src'},{name:'后端',agent:'codex',model:'gpt-x',brief:'api/'}]);
  expect(folderName('D:\\work\\shop')).toBe('shop');expect(folderName('/home/me/shop/')).toBe('shop');expect(folderName('shop')).toBe('shop');
 });
 it('reads what a newer helper says of a room and its members, and does without it from an older one',()=>{
  const old=readTeams({rooms:[{id:'r1',members:[{name:'前端',agent:'claude',status:'running',waiting:1}]}]}).rooms[0];
  expect([old.rules,old.held,old.proposed]).toEqual([null,[],[]]);
  expect(old.members[0]).toMatchObject({asked:null,said:null,queued:[],startedAt:null,turns:0,waiting:1});
  const read=readTeams({rooms:[null,'x',{id:'r2',rules:{delegate:false,depth:3,more:'x'},
   held:[{id:'h1',by:'前端',to:'测试',text:'跑一遍',reason:'relay_off',at:7},{by:'lead',to:'测试'},{id:'h3',by:'lead'},'x'],
   members:[{name:'前端',agent:'claude',status:'running',startedAt:5,turns:2,asked:{id:'a1',by:'lead',text:'补上校验',at:5,intent:'review',chain:'c1',more:1},said:{text:'做完了',at:4},
     queued:[{id:'q1',by:'后端',text:'改调用'},{by:'user',text:'no id'},7]},
    {name:'后端',agent:'codex',asked:{},said:{at:3},queued:'x',startedAt:'now',turns:-1},null]}]}).rooms[0];
  expect(read.rules).toEqual({delegate:false,relay:true,conclude:true,depth:3});
  expect(read.held).toEqual([{id:'h1',by:'前端',to:'测试',text:'跑一遍',reason:'relay_off',at:7}]);
  expect(read.members[0]).toMatchObject({startedAt:5,turns:2,asked:{id:'a1',by:'lead',text:'补上校验',at:5,intent:'review',chain:'c1'},said:{text:'做完了',at:4},queued:[{id:'q1',by:'后端',text:'改调用'}]});
  expect(read.members[1]).toMatchObject({asked:null,said:null,queued:[],startedAt:null,turns:0});
  expect(read.members).toHaveLength(2);
  expect(readTeams({rooms:[{id:'r',rules:{depth:9}},{id:'s',rules:'on'},{id:'t',rules:[]}]}).rooms.map(r=>r.rules)).toEqual([{delegate:true,relay:true,conclude:true,depth:2},null,null]);
  // What the lead proposes: one with no id or no name is left out, and what is not said is null.
  const proposed=readTeams({rooms:[{id:'r3',proposed:[{id:'p1',name:'测试',agent:'claude',agentName:'Claude Code',model:'haiku',brief:'跑测试',task:'把登录测一遍',at:9},
   {id:'p2',name:'文档'},{name:'无号'},{id:'p4'},'x']}]}).rooms[0].proposed;
  expect(proposed).toEqual([{id:'p1',name:'测试',agent:'claude',agentName:'Claude Code',model:'haiku',brief:'跑测试',task:'把登录测一遍',at:9},
   {id:'p2',name:'文档',agent:'codex',agentName:'codex',model:null,brief:'',task:null,at:0}]);
 });
 it('sends a room back whole with one rule changed, and says who asked and why an ask was held',()=>{
  const team={...room('r',[member(),member({name:'后端',agent:'codex',model:'gpt-x',brief:'api/'})]),rules:{delegate:true,relay:false,conclude:true,depth:3 as const}};
  expect(roles(team)).toEqual([{name:'前端',agent:'claude',brief:'只改 web/'},{name:'后端',agent:'codex',model:'gpt-x',brief:'api/'}]);
  expect(withRules(team,{delegate:false})).toEqual({delegate:false,relay:false,conclude:true,depth:3});
  expect(withRules(room('r',[]),{depth:1})).toEqual({delegate:true,relay:true,conclude:true,depth:1});
  expect(['user','lead','后端'].map(askedBy)).toEqual(['手机','主持','后端']);
  expect(['chain_limit','relay_off','delegate_off','queue_full','start_failed','stopped','new'].map(heldReason)).toEqual(['接力到上限','成员互叫已关闭','主持派活已关闭','它排队的事满了','没能开始，要你再叫一次','你停掉了它','没有开始']);
 });
 it('reads a clock, says how long ago, and marks a drop with a letter or two',()=>{
  expect([0,7_000,760_000,3_727_000].map(ms=>elapsed(1000,1000+ms))).toEqual(['0:00','0:07','12:40','1:02:07']);
  expect(elapsed(5000,1000)).toBe('0:00');
  expect([0,59_000,60_000,3_599_000,3_600_000,86_400_000*2].map(ms=>ago(1000,1000+ms))).toEqual(['刚刚','刚刚','1 分钟前','59 分钟前','1 小时前','2 天前']);
  expect(['前端','QA','frontend','Claude Code','Codex','  ','𠮷野','e2e-test'].map(initial)).toEqual(['前','QA','FR','CC','CO','?','𠮷','ET']);
 });
 it('lays the drops of a room out: apart, joined where two work side by side, run together when all are done',()=>{
  expect(['idle','starting','running','waiting','failed'].map(status=>dropState(member({status})))).toEqual(['idle','atwork','atwork','waiting','failed']);
  expect(dropState(member({thread:''}))).toBe('fresh');
  const gaps=(team:TeamRoom)=>{const {drops}=pool(team,0);return drops.slice(1).map((drop,i)=>drop.x-drop.r-drops[i].x-drops[i].r)};
  const four=(...status:string[])=>room('r',status.map((s,i)=>member({name:`m${i}`,status:s==='fresh'?'idle':s,thread:s==='fresh'?'':'t'})));
  expect(gaps(four('running','waiting','idle','failed'))).toEqual([14,14,14,14]);
  expect(gaps(four('running','starting','idle','running'))).toEqual([14,2,14,14]);
  // Done: those that worked run into the lead and each other; one never called or one that failed keeps its place.
  expect(gaps(four('idle','idle','fresh','idle'))).toEqual([-9,-9,14,14]);
  expect(gaps(four('idle','failed','idle','idle'))).toEqual([-9,14,14,-9]);
  expect([four('idle','idle'),four('idle','running'),four('fresh','fresh'),four('fresh','failed')].map(poolSettled)).toEqual([true,false,false,false]);
  // The pool is as wide as its drops standing apart, however they lie.
  expect([four('idle','idle','idle'),four('running','running','running'),four('fresh','fresh','fresh')].map(team=>pool(team,0).width)).toEqual([266,266,266]);
  expect(pool(four('idle','idle','idle'),0).drops.map(drop=>[drop.mark,drop.state,drop.x,drop.r])).toEqual([['CO','lead',52,24],['M0','idle',87,20],['M1','idle',118,20],['M2','idle',149,20]]);
  expect([four('running','waiting','failed'),four('idle','idle'),four('fresh'),four('running','running')].map(poolSummary)).toEqual(['1 个在做 · 1 个等手机上确认 · 1 个没有做成','都做完了','还没有人开工','2 个在做']);
 });
 it('lets a drop travel to a member that is being started or was asked a moment ago, from whoever asked',()=>{
  const ask=(by:string,at:number)=>({id:`a-${by}`,by,text:'x',at,intent:null,chain:'c'});
  const team=room('r',[member({name:'前端',status:'running',asked:ask('lead',1000)}),member({name:'后端',status:'starting',asked:ask('前端',1)}),
   member({name:'测试',status:'running',asked:ask('user',1000)}),member({name:'评审',status:'running',asked:ask('走了的',1000)}),member({name:'文档',asked:ask('lead',1000)})]);
  const {drops,passes}=pool(team,5000);
  expect(passes.map(pass=>[pass.key,pass.from,pass.to,pass.loop])).toEqual([['前端:a-lead',drops[0].x,drops[1].x,false],['后端:a-前端',drops[1].x,drops[2].x,true],['测试:a-user',null,drops[3].x,false]]);
  expect(passes[2].lift).toBe(0);expect(passes[0].lift).toBeGreaterThan(10);
  // Later only the one still being started has a drop on its way; a member is never passed something by itself.
  expect(pool(team,1000+12_000).passes.map(pass=>pass.key)).toEqual(['后端:a-前端']);
  expect(pool(room('r',[member({status:'starting',asked:ask('前端',1)})]),2).passes).toEqual([]);
 });
});
