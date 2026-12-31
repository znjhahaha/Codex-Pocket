import {describe,expect,it} from 'vitest';
import {place,projects,readHistoryAgents,readHistoryPage,shown,source,title,type HistorySession} from './history';

const session=(over:Partial<HistorySession>={}):HistorySession=>({sessionId:'s1',cwd:'D:\\work\\shop',title:'修复登录页',updatedAt:1000,threadId:null,team:null,member:null,...over});
const now=10*86400;

describe('the sessions an agent keeps, as the computer lists them',()=>{
 it('reads the agents there are, once each, leaving out what has no usable id',()=>{
  expect(readHistoryAgents({data:[{id:'claude',name:'Claude Code',installed:true},{id:'claude',name:'again'},{id:'Bad Id'},{name:'no id'},{id:'gemini'}]}))
   .toEqual([{id:'claude',name:'Claude Code'},{id:'gemini',name:'gemini'}]);
  expect(readHistoryAgents(null)).toEqual([]);
  expect(readHistoryAgents({data:'x'})).toEqual([]);
 });
 it('reads a page of sessions with where each stands, and where the next page begins',()=>{
  const page=readHistoryPage({nextCursor:'offset:50',data:[
   {sessionId:'cli-1',cwd:'D:/work',title:'Look at\nthe log',updatedAt:1797925591,threadId:null},
   {sessionId:'here',cwd:'D:/work',title:'',updatedAt:null,threadId:'t-9',team:'书架',member:'前端'},
   {sessionId:'cli-1',cwd:'D:/work'},{sessionId:'',cwd:'D:/work'},{sessionId:'no-cwd'},{sessionId:'bad\u0000id',cwd:'D:/work'}]});
  expect(page.next).toBe('offset:50');
  expect(page.sessions).toEqual([
   {sessionId:'cli-1',cwd:'D:/work',title:'Look at the log',updatedAt:1797925591,threadId:null,team:null,member:null},
   {sessionId:'here',cwd:'D:/work',title:'',updatedAt:0,threadId:'t-9',team:'书架',member:'前端'}]);
  expect(readHistoryPage({data:[]}).next).toBeNull();
  expect(readHistoryPage(undefined)).toEqual({sessions:[],next:null});
 });
 it('keeps a title on one line, as it is sent back',()=>{
  expect(title(' 第一行\r\n\t第二行\u001b[0m ')).toBe('第一行 第二行 [0m');
  expect(title('x'.repeat(2000))).toHaveLength(1024);
  expect(title(7)).toBe('');
 });
});

describe('narrowing the sessions down',()=>{
 const all=[
  session({sessionId:'old',cwd:'D:/work/shop',title:'旧的',updatedAt:now-40*86400}),
  session({sessionId:'week',cwd:'d:\\work\\shop\\',title:'上周',updatedAt:now-3*86400}),
  session({sessionId:'today',cwd:'D:/work/blog',title:'今天的 Blog',updatedAt:now-600}),
  session({sessionId:'here',cwd:'D:/work/blog',title:'已经导入',updatedAt:now-60,threadId:'t1'}),
 ];
 it('by project however its folder is spelled, by how recent, and by words in the title or folder',()=>{
  expect(shown(all,'D:/work/shop',  'all','',false,now).map(s=>s.sessionId)).toEqual(['week','old']);
  expect(shown(all,null,'week','',false,now).map(s=>s.sessionId)).toEqual(['today','week']);
  expect(shown(all,null,'today','',false,now).map(s=>s.sessionId)).toEqual(['today']);
  expect(shown(all,null,'all','blog',false,now).map(s=>s.sessionId)).toEqual(['today']);
  expect(shown(all,null,'all','SHOP',false,now).map(s=>s.sessionId)).toEqual(['week','old']);
 });
 it('leaves out those here already unless asked for them too, newest first',()=>{
  expect(shown(all,null,'all','',false,now).map(s=>s.sessionId)).toEqual(['today','week','old']);
  expect(shown(all,null,'all','',true,now).map(s=>s.sessionId)).toEqual(['here','today','week','old']);
 });
 it('names each project once, the most used first and, of as many, the one used last',()=>{
  expect(projects(all)).toEqual(['D:/work/blog','D:/work/shop']);
  expect(projects([...all,session({sessionId:'more',cwd:'D:/work/shop',updatedAt:1})])).toEqual(['D:/work/shop','D:/work/blog']);
  expect(place('D:\\Work\\Shop\\')).toBe(place('d:/work/shop'));
 });
 it('says where a session stands here',()=>{
  expect(source(session({threadId:'t',team:'书架',member:'前端'}),false)).toBe('小组成员 前端');
  expect(source(session({threadId:'t',team:'书架'}),false)).toBe('小组「书架」的主会话');
  expect(source(session({threadId:'t'}),false)).toBe('已在 Pocket');
  expect(source(session(),false)).toBeNull();
  expect(source(session(),true)).toBe('未导入');
 });
});
