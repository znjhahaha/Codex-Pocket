import {describe,expect,it} from 'vitest';
import {folderName,memberBusy,memberFailure,memberStatus,readTeams,roomsByActivity,withBrief,type TeamMember} from './teams';

const member=(over:Partial<TeamMember>={}):TeamMember=>({name:'前端',agent:'claude',agentName:'Claude Code',model:null,brief:'只改 web/',store:'s',thread:'t',status:'idle',turn:null,error:null,waiting:0,...over});
const room=(id:string,members:TeamMember[],updatedAt=1)=>({id,lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:\\work\\shop',title:'修复登录页',members,notice:null,updatedAt});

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
});
