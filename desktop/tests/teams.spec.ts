import {test,expect,type Page} from '@playwright/test';

// A made-up computer with one conversation that has a team in it. No native application and no real credentials.
// Without `rooms` the helper is one from before `team.v2`: it says nothing of rules, of what was asked or of what waits.
async function open(page:Page,rooms?:unknown[],modelSelection=false) {
 await page.addInitScript(({rooms,modelSelection})=>{
  const now=()=>Date.now()/1000,G='a'.repeat(64);
  const state:any={platform:'windows',computerName:'Studio PC',desired:true,supervisor:{phase:'running',pid:1,childPid:2,updatedAt:now(),failures:0},relay:{state:'connected',host:'relay.invalid'},
   devices:[{id:'phone',name:'测试手机',createdAt:1780000000}],processes:[{name:'desktop',role:'desktop',state:'在线'}],version:'1.0.9',startup:true,startupStatus:'known',
   installation:{consistent:true,installedVersion:'1.0.9',installedGeneration:G,ui:{generation:G,state:'current',runningVerified:true},supervisor:{generation:G,state:'current',runningVerified:true},helper:{generation:G,state:'current',runningVerified:true,pid:2}},
   routes:{routes:[{id:'lan',kind:'lan',url:'tls://192.168.1.20:17891',priority:0}],policy:'automatic',routePreferences:{routes:[],policy:'automatic',lan:{bind:'192.168.1.20:17891',mdns:true},gateway:{bind:'127.0.0.1:17892'}}},
   updates:{automatic:true,phase:'current',version:'1.0.9',generation:G,downloadedBytes:0,totalBytes:0},activity:{activeTurns:0,pendingQuestions:0},keepAwake:{supported:true,enabled:false,holding:false},issues:[]};
  const teams:any={modelSelection,rooms:rooms??[{id:'room-1',lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:/work/shop',title:'修复登录页',updatedAt:5,notice:'chain_limit',members:[
    {name:'前端',agent:'claude',agentName:'Claude Code',brief:'只改 web/',store:'s',thread:'t',status:'running',turn:'t1',error:null,waiting:1},
    {name:'后端',agent:'codex',agentName:'Codex',brief:'',store:'',thread:'',status:'idle',turn:null,error:null,waiting:0}]}],
   templates:[{id:'tpl-1',name:'全栈小组',cwd:'D:/work/shop',roles:[{name:'前端',agent:'claude',brief:''},{name:'测试',agent:'codex',brief:''}]}]};
  (window as any).calls=[];
  (window as any).__TAURI_INTERNALS__={invoke:async(cmd:string,args:any)=>{
   (window as any).calls.push({cmd,args});
   if(cmd==='dashboard')return {...state,supervisor:{...state.supervisor,updatedAt:now()},connection:{phase:'connected',connected:true,available:true,configuredRoutes:1,usableRoutes:1,readyRouteIds:['lan'],helperUpdatedAt:now()}};
   if(cmd==='detect_lan')return [];
   if(cmd==='teams')return teams;
   if(cmd==='team_models'){
    if(args.agent==='codex'&&(window as any).calls.filter((c:any)=>c.cmd===cmd&&c.args.agent==='codex').length===1)throw Error('offline');
    return {agent:args.agent,data:args.agent==='codex'?[{model:'gpt-x'}]:[{model:'sonnet',displayName:'Sonnet',isDefault:true},{model:'opus',displayName:'Opus'}]};
   }
   if(cmd==='team_stop'){for(const member of teams.rooms[0].members)if(!args.member||member.name===args.member){member.status='idle';member.waiting=0}return {room:teams.rooms[0]}}
   if(cmd==='team_members'){teams.rooms[0].members=teams.rooms[0].members.map((member:any)=>({...member,model:args.members.find((next:any)=>next.name===member.name)?.model,brief:args.members.find((next:any)=>next.name===member.name)?.brief??member.brief}));if(args.rules)teams.rooms[0].rules=args.rules;return {room:teams.rooms[0]}}
   if(cmd==='team_unqueue'){for(const member of teams.rooms[0].members)if(member.name===args.member){member.queued=member.queued.filter((wait:any)=>args.id&&wait.id!==args.id);member.waiting=member.queued.length}return {room:teams.rooms[0]}}
   if(cmd==='team_held_forget'){teams.rooms[0].held=teams.rooms[0].held.filter((ask:any)=>args.id&&ask.id!==args.id);return {room:teams.rooms[0]}}
   if(cmd==='team_template_delete'){teams.templates=teams.templates.filter((template:any)=>template.id!==args.id);return {templates:teams.templates}}
   return null;
  }};
 },{rooms,modelSelection});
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
 const front=room.getByRole('listitem',{name:'前端',exact:true}),back=room.getByRole('listitem',{name:'后端',exact:true});
 // The pool at its head says the same to someone who cannot see the drops.
 await expect(room.getByRole('img',{name:'主持 Codex，前端 进行中 · 还有 1 件在等，后端 还没有被叫过'})).toBeVisible();
 await expect(room.locator('.team-pool')).toContainText('1 个在做');
 await expect(front).toContainText('Claude Code');
 await expect(front).toContainText('进行中 · 还有 1 件在等');
 await expect(front).toContainText('只改 web/');
 await expect(back).toContainText('还没有被叫过');
 await expect(back).toContainText('没有写分工');
 await expect(room).toContainText('成员之间的接力到了上限');
 // An older helper keeps no rules and holds nothing back: the room is not given switches that would change nothing.
 await expect(room.getByRole('group')).toHaveCount(0);
 await expect(room.getByRole('switch')).toHaveCount(0);
 await expect(room.getByRole('button',{name:/对话模型/})).toHaveCount(0);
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

test('models are requested on demand, set per member for the next turn, and can follow the conversation again',async({page},info)=>{
 await open(page,undefined,true);
 await page.keyboard.press('Control+5');
 const front=page.getByRole('listitem',{name:'前端',exact:true}),back=page.getByRole('listitem',{name:'后端',exact:true});
 const toggle=front.getByRole('button',{name:/对话模型/});
 await expect(toggle).toHaveText('跟随对话');
 expect(await calls(page,'team_models')).toEqual([]);
 await toggle.focus();await page.keyboard.press('Enter');
 await expect(front.getByText('Claude Code · 下一轮生效')).toBeVisible();
 await expect(front.getByRole('button',{name:/Sonnet.*默认/})).toBeVisible();
 expect(await calls(page,'team_models')).toEqual([{roomId:'room-1',member:'前端',agent:'claude'}]);
 await page.screenshot({path:info.outputPath('member-models.png'),animations:'disabled'});
 await front.getByRole('button',{name:/Opus/}).click();
 await expect(toggle).toHaveText('opus');
 await back.getByRole('button',{name:'对话模型：默认模型'}).click();
 await back.getByRole('button',{name:'重新读取'}).click();
 await back.getByRole('button',{name:'gpt-x'}).click();
 await expect(back.getByRole('button',{name:'对话模型：gpt-x'})).toBeVisible();
 await toggle.click();
 await expect(front.getByRole('button',{name:/Opus/})).toHaveAttribute('aria-pressed','true');
 await front.getByRole('button',{name:/^跟随对话/}).click();
 await expect(toggle).toHaveText('跟随对话');
 const a={name:'前端',agent:'claude',brief:'只改 web/'},b={name:'后端',agent:'codex',brief:''};
 expect(await calls(page,'team_members')).toEqual([
  {roomId:'room-1',members:[{...a,model:'opus'},b]},
  {roomId:'room-1',members:[{...a,model:'opus'},{...b,model:'gpt-x'}]},
  {roomId:'room-1',members:[a,{...b,model:'gpt-x'}]}]);
 expect(await page.evaluate(()=>[...new Set((window as any).calls.map((c:any)=>c.cmd).filter((s:string)=>s.startsWith('team')))].sort())).toEqual(['team_members','team_models','teams']);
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
 await page.keyboard.press('Control+6');
 await expect(page.getByRole('heading',{name:'历史会话',level:1})).toBeVisible();
});

// A room as a helper with `team.v2` keeps it: the rules, what each member was asked and said, what waits, what was held.
const said='表单已经拆成两部分，提交时先在本地校验再发请求。'.repeat(12);
const newer=()=>{
 const ms=Date.now(),member=(name:string,agent:string,agentName:string,more:object)=>({name,agent,agentName,brief:'',store:'s',thread:'t',status:'idle',turn:null,error:null,waiting:0,asked:null,said:null,queued:[],startedAt:null,turns:0,...more});
 return [{id:'room-1',lead:{store:'c',thread:'c1',agent:'codex',name:'Codex'},cwd:'D:/work/shop',title:'修复登录页',updatedAt:5,notice:'chain_limit',rules:{delegate:true,relay:false,conclude:true,depth:2},
  held:[{id:'h-1',by:'后端',to:'测试',text:'把接口的用例跑一遍',reason:'relay_off',at:ms-90_000}],
  members:[
   member('前端','claude','Claude Code',{brief:'只改 web/',status:'running',turn:'t1',waiting:1,turns:2,startedAt:ms-125_000,asked:{id:'a-1',by:'lead',text:'把登录页的表单校验补上',at:ms-125_000,intent:null,chain:'c'},
    said:{text:said,at:ms-600_000},queued:[{id:'q-1',by:'后端',text:'字段改名了，请求那边跟着改'}]}),
   member('后端','codex','Codex',{status:'waiting',turn:'t2',startedAt:ms-30_000,asked:{id:'a-2',by:'user',text:'失败时返回明确的错误码',at:ms-30_000,intent:null,chain:'d'}}),
   member('测试','codex','Codex',{turns:1,asked:{id:'a-3',by:'前端',text:'跑一遍登录的用例',at:ms-900_000,intent:'review',chain:'c'},said:{text:'40 个通过，2 个失败。',at:ms-800_000}}),
  ]}];
};

test('a room shows what each member is doing, puts aside what waits or was not started, and changes its rules',async({page})=>{
 await open(page,newer());
 await page.getByRole('navigation',{name:'主导航'}).getByRole('button',{name:'小组',exact:true}).click();
 const room=page.getByRole('article',{name:'修复登录页'});
 const front=room.getByRole('listitem',{name:'前端',exact:true}),back=room.getByRole('listitem',{name:'后端',exact:true}),qa=room.getByRole('listitem',{name:'测试',exact:true});
 await expect(room.locator('.team-pool')).toContainText('1 个在做 · 1 个等手机上确认');
 // What it is doing, who asked, and for how long; the reader asks from a phone.
 await expect(front).toContainText('正在做');
 await expect(front).toContainText('把登录页的表单校验补上');
 await expect(front).toContainText('主持 叫的');
 await expect(front).toContainText('Claude Code · 做完 2 轮');
 await expect(front.locator('.team-clock')).toHaveText(/^2:\d\d$/);
 await expect(back).toContainText('手机 叫的');
 await expect(back).toContainText('等手机上确认');
 await expect(qa).toContainText('上次做');
 await expect(qa).toContainText('前端 叫的 · 评审 · 15 分钟前');
 await expect(qa).toContainText('40 个通过，2 个失败。');
 // What it last said is a few lines until the rest is asked for; a short answer has nothing to open.
 const more=front.getByRole('button',{name:'展开'});
 await expect(more).toHaveAttribute('aria-expanded','false');
 const lines=front.locator('.said p'),short=await lines.evaluate(node=>node.clientHeight);
 await more.click();
 await expect(front.getByRole('button',{name:'收起'})).toHaveAttribute('aria-expanded','true');
 expect(await lines.evaluate(node=>node.clientHeight)).toBeGreaterThan(short);
 await expect(qa.getByRole('button',{name:'展开'})).toHaveCount(0);
 // What waits for a member can be taken away.
 await expect(front.locator('.team-queue')).toContainText('后端字段改名了，请求那边跟着改');
 await front.getByRole('button',{name:'不用做了'}).click();
 expect(await calls(page,'team_unqueue')).toEqual([{roomId:'room-1',member:'前端',id:'q-1'}]);
 await expect(front.locator('.team-queue')).toHaveCount(0);
 // An ask that a rule held back says who wanted whom to do what and why; from here it can only be put aside.
 const held=room.getByRole('group',{name:'没有开始的请求'});
 await expect(held).toContainText('后端 想让 测试：把接口的用例跑一遍');
 await expect(held).toContainText('成员互叫已关闭');
 await expect(held).toContainText('要不要开始，在手机上定');
 await expect(held.getByRole('button')).toHaveText(['不用了']);
 await held.getByRole('button',{name:'不用了'}).click();
 expect(await calls(page,'team_held_forget')).toEqual([{roomId:'room-1',id:'h-1'}]);
 await expect(held).toHaveCount(0);
 // The rules go back whole with the members as they are.
 const rules=room.getByRole('group',{name:'小组规则'}),members=[{name:'前端',agent:'claude',brief:'只改 web/'},{name:'后端',agent:'codex',brief:''},{name:'测试',agent:'codex',brief:''}];
 await expect(rules.getByRole('switch')).toHaveCount(3);
 await expect(rules.getByRole('switch',{name:'主持可以派活'})).toHaveAttribute('aria-checked','true');
 await expect(rules.getByRole('switch',{name:'成员可以互相叫'})).toHaveAttribute('aria-checked','false');
 await rules.getByRole('switch',{name:'成员可以互相叫'}).click();
 await expect(rules.getByRole('switch',{name:'成员可以互相叫'})).toHaveAttribute('aria-checked','true');
 await rules.getByText('做完后主持汇总').click();
 await expect(rules.getByRole('switch',{name:'做完后主持汇总'})).toHaveAttribute('aria-checked','false');
 const depth=rules.getByRole('group',{name:'接力层数'});
 await expect(depth.getByRole('button',{name:'2'})).toHaveAttribute('aria-pressed','true');
 await depth.getByRole('button',{name:'3'}).focus();
 await page.keyboard.press('Enter');
 await expect(depth.getByRole('button',{name:'3'})).toHaveAttribute('aria-pressed','true');
 expect(await calls(page,'team_members')).toEqual([
  {roomId:'room-1',members,rules:{delegate:true,relay:true,conclude:true,depth:2}},
  {roomId:'room-1',members,rules:{delegate:true,relay:true,conclude:false,depth:2}},
  {roomId:'room-1',members,rules:{delegate:true,relay:true,conclude:false,depth:3}}]);
 // Nothing here writes to a member or starts one: no field, no retry, and only the commands that watch and tidy were used.
 await expect(page.locator('main input,main textarea,main [contenteditable]')).toHaveCount(0);
 await expect(page.locator('main').getByRole('button',{name:/重试|发送|开始|新建/})).toHaveCount(0);
 const used=await page.evaluate(()=>[...new Set((window as any).calls.map((call:any)=>call.cmd).filter((cmd:string)=>cmd.startsWith('team')))].sort());
 expect(used).toEqual(['team_held_forget','team_members','team_unqueue','teams']);
});

test('the pool moves with the work, keeps its marks sharp, and stands still when motion is turned down',async({page})=>{
 await open(page,newer());
 await page.getByRole('navigation',{name:'主导航'}).getByRole('button',{name:'小组',exact:true}).click();
 const pool=page.locator('.team-pool svg');
 await expect(pool).toBeVisible();
 const moving=()=>pool.evaluate(svg=>svg.getAnimations({subtree:true}).filter(animation=>animation.playState==='running').length);
 await expect.poll(moving).toBeGreaterThan(0);
 // The drops go through the filter that runs them together; what is written on them does not.
 expect(await pool.evaluate(svg=>{
  const fused=svg.querySelector('g[filter]')!;
  return {filter:!!svg.querySelector(fused.getAttribute('filter')!.slice(4,-1)),drops:fused.querySelectorAll('.team-drop').length,written:fused.querySelectorAll('text').length,marks:[...svg.querySelectorAll('.team-marks text')].map(mark=>mark.textContent)};
 })).toEqual({filter:true,drops:4,written:0,marks:['CO','前','后','测']});
 await page.emulateMedia({reducedMotion:'reduce'});
 await expect.poll(moving).toBe(0);
 await expect(pool).toBeVisible();
});
