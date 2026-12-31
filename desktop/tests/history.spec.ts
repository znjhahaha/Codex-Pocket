import {test,expect,type Page} from '@playwright/test';

// A made-up computer with Claude Code installed and four sessions of its own. No native application and no real credentials.
async function open(page:Page,failing=false) {
 await page.addInitScript(({failing})=>{
  const now=()=>Date.now()/1000,G='a'.repeat(64);
  const state:any={platform:'windows',computerName:'Studio PC',desired:true,supervisor:{phase:'running',pid:1,childPid:2,updatedAt:now(),failures:0},relay:{state:'connected',host:'relay.invalid'},
   devices:[{id:'phone',name:'测试手机',createdAt:1780000000}],processes:[{name:'desktop',role:'desktop',state:'在线'}],version:'1.0.9',startup:true,startupStatus:'known',
   installation:{consistent:true,installedVersion:'1.0.9',installedGeneration:G,ui:{generation:G,state:'current',runningVerified:true},supervisor:{generation:G,state:'current',runningVerified:true},helper:{generation:G,state:'current',runningVerified:true,pid:2}},
   routes:{routes:[{id:'lan',kind:'lan',url:'tls://192.168.1.20:17891',priority:0}],policy:'automatic',routePreferences:{routes:[],policy:'automatic',lan:{bind:'192.168.1.20:17891',mdns:true},gateway:{bind:'127.0.0.1:17892'}}},
   updates:{automatic:true,phase:'current',version:'1.0.9',generation:G,downloadedBytes:0,totalBytes:0},activity:{activeTurns:0,pendingQuestions:0},keepAwake:{supported:true,enabled:false,holding:false},issues:[]};
  const at=Math.floor(now());
  const sessions:any[]=[
   {sessionId:'blog',cwd:'D:/work/blog',title:'写博客',updatedAt:at-600,threadId:null},
   {sessionId:'shop',cwd:'D:/work/shop',title:'修复登录页',updatedAt:at-3*86400,threadId:null},
   {sessionId:'old',cwd:'D:/work/shop',title:'',updatedAt:at-60*86400,threadId:null},
   {sessionId:'member',cwd:'D:/work/shop',title:'前端的活',updatedAt:at-60,threadId:'t-9',team:'书架',member:'前端'}];
  (window as any).calls=[];
  (window as any).__TAURI_INTERNALS__={invoke:async(cmd:string,args:any)=>{
   (window as any).calls.push({cmd,args});
   if(cmd==='dashboard')return {...state,supervisor:{...state.supervisor,updatedAt:now()},connection:{phase:'connected',connected:true,available:true,configuredRoutes:1,usableRoutes:1,readyRouteIds:['lan'],helperUpdatedAt:now()}};
   if(cmd==='detect_lan')return [];
   if(cmd==='agent_history_agents')return {data:[{id:'gemini',name:'Gemini CLI',installed:true},{id:'claude',name:'Claude Code',installed:true}]};
   if(cmd==='agent_history_list'){
    if(args.agent==='gemini')throw {code:'control_unsupported',stage:'history',message:'这一项在这台电脑上用不了：智能体或后台助手没有提供它。',retryable:true,operationId:''};
    return {agent:args.agent,data:sessions,nextCursor:null};
   }
   if(cmd==='agent_history_import'){
    if(failing&&args.sessionId==='old')throw {code:'control_rejected',stage:'history',message:'本机助手拒绝了此请求。',retryable:true,operationId:''};
    const found=sessions.find(s=>s.sessionId===args.sessionId);found.threadId='t-'+args.sessionId;
    return {agent:args.agent,threadId:found.threadId,imported:true};
   }
   return null;
  }};
 },{failing});
 await page.goto('/',{waitUntil:'domcontentloaded'});
 await expect(page.getByRole('heading',{name:'一切就绪，接着聊。'})).toBeVisible();
 await page.getByRole('navigation',{name:'主导航'}).getByRole('button',{name:'历史会话',exact:true}).click();
 await expect(page.getByRole('heading',{name:'历史会话',level:1})).toBeVisible();
}
const calls=(page:Page,cmd:string)=>page.evaluate(name=>(window as any).calls.filter((c:any)=>c.cmd===name).map((c:any)=>c.args),cmd);

test('an agent\'s own sessions are narrowed down and those chosen are brought in one after another',async({page})=>{
 await open(page,true);
 // Claude Code is looked through first; those here already are left out until asked for.
 await expect(page.getByRole('heading',{name:'Claude Code 的会话'})).toBeVisible();
 const list=page.locator('.history-list');
 await expect(list.locator('li')).toHaveCount(3);
 await expect(list).toContainText('未命名会话');
 await page.getByLabel('显示已在 Pocket 的').check();
 await expect(list.locator('li')).toHaveCount(4);
 await expect(list).toContainText('小组成员 前端');
 await expect(list).toContainText('未导入');
 await page.getByLabel('显示已在 Pocket 的').uncheck();
 // How recent, which project, and words.
 await page.getByRole('group',{name:'时间'}).getByRole('button',{name:'7 天'}).click();
 await expect(list.locator('li')).toHaveCount(2);
 await page.getByRole('group',{name:'时间'}).getByRole('button',{name:'全部'}).click();
 await page.getByLabel('项目').selectOption({label:'shop'});
 await expect(list.locator('li')).toHaveCount(2);
 await page.getByLabel('搜索标题或目录').fill('登录');
 await expect(list.locator('li')).toHaveCount(1);
 await page.getByLabel('搜索标题或目录').fill('');
 // All of what is shown, one after another; one refused is said with why, and the list is read again.
 await page.getByLabel('全选').check();
 await page.getByRole('button',{name:'导入 2 个会话'}).click();
 await expect(page.getByText('已导入 1 个会话')).toBeVisible();
 await expect(page.getByText('1 个没有导入：本机助手拒绝了此请求。')).toBeVisible();
 expect((await calls(page,'agent_history_import')).map((a:any)=>[a.agent,a.sessionId,a.cwd])).toEqual([['claude','shop','D:/work/shop'],['claude','old','D:/work/shop']]);
 expect((await calls(page,'agent_history_list')).length).toBe(2);
 await expect(list.locator('li')).toHaveCount(1);
 await expect(page.getByRole('button',{name:'选择要导入的会话'})).toBeDisabled();
});

test('an agent that keeps no sessions to list says why, and another is looked through instead',async({page})=>{
 await open(page);
 await page.getByRole('group',{name:'智能体'}).getByRole('button',{name:'Gemini CLI'}).click();
 await expect(page.getByRole('alert')).toContainText('智能体或后台助手没有提供它');
 await page.getByRole('group',{name:'智能体'}).getByRole('button',{name:'Claude Code'}).click();
 await expect(page.locator('.history-list li')).toHaveCount(3);
 await expect(page.getByRole('alert')).toHaveCount(0);
});
