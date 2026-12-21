import {test,expect,type Page} from '@playwright/test';

// A made-up computer with one conversation that has a team in it. No native application and no real credentials.
async function open(page:Page) {
 await page.addInitScript(()=>{
  const now=()=>Date.now()/1000,G='a'.repeat(64);
  const state:any={platform:'windows',computerName:'Studio PC',desired:true,supervisor:{phase:'running',pid:1,childPid:2,updatedAt:now(),failures:0},relay:{state:'connected',host:'relay.invalid'},
   devices:[{id:'phone',name:'测试手机',createdAt:1780000000}],processes:[{name:'desktop',role:'desktop',state:'在线'}],version:'1.0.9',startup:true,startupStatus:'known',
   installation:{consistent:true,installedVersion:'1.0.9',installedGeneration:G,ui:{generation:G,state:'current',runningVerified:true},supervisor:{generation:G,state:'current',runningVerified:true},helper:{generation:G,state:'current',runningVerified:true,pid:2}},
   routes:{routes:[{id:'lan',kind:'lan',url:'tls://192.168.1.20:17891',priority:0}],policy:'automatic',routePreferences:{routes:[],policy:'automatic',lan:{bind:'192.168.1.20:17891',mdns:true},gateway:{bind:'127.0.0.1:17892'}}},
   updates:{automatic:true,phase:'current',version:'1.0.9',generation:G,downloadedBytes:0,totalBytes:0},activity:{activeTurns:0,pendingQuestions:0},keepAwake:{supported:true,enabled:false,holding:false},issues:[]};
  const teams:any={rooms:[{id:'room-1',lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:/work/shop',title:'修复登录页',updatedAt:5,notice:'chain_limit',members:[
    {name:'前端',agent:'claude',agentName:'Claude Code',brief:'只改 web/',store:'s',thread:'t',status:'running',turn:'t1',error:null,waiting:1},
    {name:'后端',agent:'codex',agentName:'Codex',brief:'',store:'',thread:'',status:'idle',turn:null,error:null,waiting:0}]}],
   templates:[{id:'tpl-1',name:'全栈小组',cwd:'D:/work/shop',roles:[{name:'前端',agent:'claude',brief:''},{name:'测试',agent:'codex',brief:''}]}]};
  (window as any).calls=[];
  (window as any).__TAURI_INTERNALS__={invoke:async(cmd:string,args:any)=>{
   (window as any).calls.push({cmd,args});
   if(cmd==='dashboard')return {...state,supervisor:{...state.supervisor,updatedAt:now()},connection:{phase:'connected',connected:true,available:true,configuredRoutes:1,usableRoutes:1,readyRouteIds:['lan'],helperUpdatedAt:now()}};
   if(cmd==='detect_lan')return [];
   if(cmd==='teams')return teams;
   if(cmd==='team_stop'){for(const member of teams.rooms[0].members)if(!args.member||member.name===args.member){member.status='idle';member.waiting=0}return {room:teams.rooms[0]}}
   if(cmd==='team_members'){teams.rooms[0].members=teams.rooms[0].members.map((member:any)=>({...member,brief:args.members.find((next:any)=>next.name===member.name)?.brief??member.brief}));return {room:teams.rooms[0]}}
   if(cmd==='team_template_delete'){teams.templates=teams.templates.filter((template:any)=>template.id!==args.id);return {templates:teams.templates}}
   return null;
  }};
 });
 await page.goto('/',{waitUntil:'domcontentloaded'});
 await expect(page.getByRole('heading',{name:'一切就绪，接着聊。'})).toBeVisible();
}
const calls=(page:Page,cmd:string)=>page.evaluate(name=>(window as any).calls.filter((c:any)=>c.cmd===name).map((c:any)=>c.args),cmd);

test('the teams page shows who is in which conversation, stops a member and rewrites a part',async({page})=>{
 await open(page);
 await page.getByRole('navigation',{name:'主导航'}).getByRole('button',{name:'小组',exact:true}).click();
 await expect(page.getByRole('heading',{name:'小组',level:1})).toBeVisible();
 const room=page.getByRole('article',{name:'修复登录页'});
 await expect(room).toContainText('shop · 主持 Codex');
 const front=room.getByRole('listitem').filter({hasText:'前端'}),back=room.getByRole('listitem').filter({hasText:'后端'});
 await expect(front).toContainText('Claude Code');
 await expect(front).toContainText('进行中 · 还有 1 件在等');
 await expect(front).toContainText('只改 web/');
 await expect(back).toContainText('还没有被叫过');
 await expect(back).toContainText('没有写分工');
 await expect(room).toContainText('成员之间已经接力了两层');
 // A team is spoken to on a phone: there is nowhere here to write to a member.
 await expect(page.locator('main input,main textarea,main [contenteditable]')).toHaveCount(0);
 await expect(back.getByRole('button',{name:'停止'})).toHaveCount(0);
 // Stopped by its name; the page then says how it stands.
 await front.getByRole('button',{name:'停止'}).click();
 expect(await calls(page,'team_stop')).toEqual([{roomId:'room-1',member:'前端'}]);
 await expect(front).toContainText('空闲');
 await expect(front.getByRole('button',{name:'停止'})).toHaveCount(0);
 // A part is rewritten in place, and the others' parts go back as they were.
 await back.getByRole('button',{name:'改分工'}).click();
 await page.getByRole('textbox',{name:'后端 的分工'}).fill('  api/ 目录  ');
 await back.getByRole('button',{name:'保存'}).click();
 expect(await calls(page,'team_members')).toEqual([{roomId:'room-1',members:[{name:'前端',agent:'claude',brief:'只改 web/'},{name:'后端',agent:'codex',brief:'api/ 目录'}]}]);
 await expect(back).toContainText('api/ 目录');
 await expect(page.getByRole('textbox')).toHaveCount(0);
 // The teams kept to be used again are tidied here.
 const kept=page.locator('.setting-row').filter({hasText:'全栈小组'});
 await expect(kept).toContainText('前端、测试 · shop');
 await kept.getByRole('button',{name:'删除'}).click();
 expect(await calls(page,'team_template_delete')).toEqual([{id:'tpl-1'}]);
 await expect(page.getByText('在手机的小组面板里点「存为常用小组」')).toBeVisible();
});

test('the page is the fifth by its number key, and the four before it keep theirs',async({page})=>{
 await open(page);
 await page.keyboard.press('Control+5');
 await expect(page.getByRole('heading',{name:'小组',level:1})).toBeVisible();
 await page.keyboard.press('Control+3');
 await expect(page.getByRole('heading',{name:'更新与修复',level:1})).toBeVisible();
 await page.keyboard.press('Control+4');
 await expect(page.getByRole('heading',{name:'偏好设置',level:1})).toBeVisible();
 await expect(page.locator('.shortcut-list')).toContainText('小组');
});
