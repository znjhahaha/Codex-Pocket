import {test,expect,type Page} from '@playwright/test';

// A made-up snapshot of a healthy, connected computer. No native application and no real credentials.
async function open(page:Page,more:Record<string,unknown>={}) {
 await page.addInitScript((extra)=>{
  const now=()=>Date.now()/1000,G='a'.repeat(64);
  const state:any={platform:'windows',computerName:'Studio PC',desired:true,supervisor:{phase:'running',pid:1,childPid:2,updatedAt:now(),failures:0},relay:{state:'connected',host:'relay.invalid'},
   devices:[{id:'phone',name:'测试手机',createdAt:1780000000}],processes:[{name:'desktop',role:'desktop',state:'在线'}],version:'1.0.9',startup:true,startupStatus:'known',
   installation:{consistent:true,installedVersion:'1.0.9',installedGeneration:G,ui:{generation:G,state:'current',runningVerified:true},supervisor:{generation:G,state:'current',runningVerified:true},helper:{generation:G,state:'current',runningVerified:true,pid:2}},
   routes:{routes:[{id:'lan',kind:'lan',url:'tls://192.168.1.20:17891',priority:0}],policy:'automatic',routePreferences:{routes:[],policy:'automatic',lan:{bind:'192.168.1.20:17891',mdns:true},gateway:{bind:'127.0.0.1:17892'}}},
   updates:{automatic:true,phase:'current',version:'1.0.9',generation:G,downloadedBytes:0,totalBytes:0},
   activity:{activeTurns:2,pendingQuestions:1},keepAwake:{supported:true,enabled:false,holding:false},issues:[],...extra};
  (window as any).fixture=state;(window as any).calls=[];
  (window as any).__TAURI_INTERNALS__={invoke:async(cmd:string,args:any)=>{
   (window as any).calls.push({cmd,args});
   if(cmd==='dashboard'&&state.failDashboard)throw Error('fixture: dashboard unavailable');
   if(cmd==='dashboard')return {...state,supervisor:{...state.supervisor,updatedAt:now()},connection:{phase:state.desired?'connected':'stopped',connected:state.desired,available:state.desired,configuredRoutes:1,usableRoutes:1,readyRouteIds:['lan'],helperUpdatedAt:now()}};
   if(cmd==='detect_lan')return [];
   if(cmd==='set_keep_awake'){state.keepAwake={...state.keepAwake,enabled:args.enabled};return}
   if(cmd==='set_remote'){state.desired=args.enabled;return}
   if(cmd==='export_diagnostics')return 'C:\\Users\\me\\AppData\\Local\\CodexPocketDiagnostics\\diagnostics-1780000000.json';
   if(cmd==='pair_device')return {payload:'SANITIZED-UI-FIXTURE-NOT-A-PAIRING-CREDENTIAL',expiresAt:now()+300,baselineIds:['phone']};
   if(cmd==='assistant_storage_read')return {defaultFolder:'fixture',sharedDatabase:{diskBytes:0,fileBytes:0},cache:{diskBytes:50,count:1,canClean:true},conversations:[]};
   if(cmd==='set_startup'){state.startup=args.enabled;return}
   return null;
  }};
 },more);
 await page.goto('/',{waitUntil:'domcontentloaded'});
 await expect(page.getByRole('heading',{name:'一切就绪，接着聊。'})).toBeVisible();
}
const calls=(page:Page,cmd:string)=>page.evaluate(name=>(window as any).calls.filter((c:any)=>c.cmd===name),cmd);

test('the sidebar names the page, the state and what Codex is doing',async({page})=>{
 await open(page);
 const nav=page.getByRole('navigation',{name:'主导航'});
 await expect(nav.getByRole('button')).toHaveText(['概览','设备与连接','小组','历史会话','更新与修复','设置']);
 // The count beside an entry is drawn, not said: the entry keeps its own name.
 await expect(nav.getByRole('button',{name:'设备与连接',exact:true})).toHaveAttribute('data-count','1');
 await expect(page.locator('.side-status')).toContainText('已连接');
 await expect(page.locator('.side-status')).toContainText('Codex 正在运行 2 个任务');
 await expect(page.locator('.activity-strip')).toContainText('1 项等待你确认');
 // The pill is on the first entry and moves to the one chosen.
 const pill=()=>page.locator('.nav-pill').evaluate(e=>new DOMMatrix(getComputedStyle(e).transform).m42);
 expect(await pill()).toBe(0);
 await nav.getByRole('button',{name:'设置',exact:true}).click();
 await expect(page.getByRole('heading',{name:'偏好设置',exact:true})).toBeVisible();
 // 设置 is the sixth entry, 46 px each.
 await expect.poll(pill).toBe(230);
 // The sidebar does not scroll away with a long page.
 await page.getByRole('region',{name:'Pocket 存储管理'}).scrollIntoViewIfNeeded();
 await expect(page.locator('.side-status')).toBeInViewport();
 expect(await page.locator('.app-sidebar').evaluate(e=>getComputedStyle(e).position)).toBe('relative');
});

test('nothing is said about work the helper could not count',async({page})=>{
 await open(page,{activity:null});
 await expect(page.locator('.activity-strip')).toHaveCount(0);
 await expect(page.locator('.side-status')).toContainText('Studio PC');
 await expect(page.getByText('空闲',{exact:false})).toHaveCount(0);
});

test('quick actions do what they say and the exported file can be shown',async({page})=>{
 await open(page);
 const actions=page.getByRole('group',{name:'快捷操作'});
 await expect(actions.getByRole('button')).toHaveCount(4);
 await actions.getByRole('button',{name:'打开 Codex',exact:true}).click();
 await expect.poll(()=>calls(page,'open_codex')).toHaveLength(1);
 await expect(actions.getByRole('button',{name:'更换连接方式',exact:true})).toContainText('局域网');
 await actions.getByRole('button',{name:'导出诊断',exact:true}).click();
 const notice=page.getByRole('status').filter({hasText:'诊断已保存'});
 await expect(notice).toContainText('diagnostics-1780000000.json');
 await notice.getByRole('button',{name:'打开所在文件夹'}).click();
 await expect.poll(()=>calls(page,'reveal_diagnostics')).toEqual([{cmd:'reveal_diagnostics',args:{path:'C:\\Users\\me\\AppData\\Local\\CodexPocketDiagnostics\\diagnostics-1780000000.json'}}]);
 // A later notice does not keep the button of this one.
 await page.getByRole('button',{name:'关闭通知'}).click();
 await page.getByRole('button',{name:'暂停连接',exact:true}).click();
 await page.getByRole('dialog').getByRole('button',{name:'暂停连接',exact:true}).click();
 await expect(page.getByRole('status').filter({hasText:'远程连接已暂停'})).toBeVisible();
 await expect(page.getByRole('button',{name:'打开所在文件夹'})).toHaveCount(0);
 await actions.getByRole('button',{name:'检查更新',exact:true}).click();
 await expect(page.getByRole('heading',{name:'更新与修复',exact:true})).toBeVisible();
 await expect.poll(()=>calls(page,'check_updates')).toHaveLength(1);
});

test('the command palette finds an action by typing and runs it from the keyboard',async({page})=>{
 await open(page);
 await page.keyboard.press('Control+k');
 const palette=page.getByRole('dialog',{name:'命令面板'});
 const field=palette.getByRole('combobox',{name:'搜索操作'});
 await expect(field).toBeFocused();
 await expect(palette.getByRole('option').first()).toHaveAttribute('aria-selected','true');
 await field.fill('主题');
 // A title that begins with what was typed leads, then titles that hold it, then a match in the keywords alone.
 await expect(palette.getByRole('option')).toHaveText([/主题跟随系统/,/浅色主题/,/深色主题/,/设置/]);
 await page.keyboard.press('ArrowDown');
 await page.keyboard.press('ArrowDown');
 await expect(palette.getByRole('option',{name:/深色主题/})).toHaveAttribute('aria-selected','true');
 await page.keyboard.press('Enter');
 await expect(palette).toHaveCount(0);
 await expect(page.locator('html')).toHaveAttribute('data-theme','dark');
 // Escape closes it and nothing runs; a word nothing has is said to have found nothing.
 await page.keyboard.press('Control+k');
 await palette.getByRole('combobox').fill('不存在的操作');
 await expect(palette.getByRole('status')).toContainText('没有找到');
 await page.keyboard.press('Escape');
 await expect(palette).toHaveCount(0);
 // Opened from the sidebar, it turns the page and gives the focus back to where it was opened from.
 await page.getByRole('button',{name:'打开命令面板'}).click();
 await palette.getByRole('combobox').fill('设备');
 await page.keyboard.press('Enter');
 await expect(page.getByRole('heading',{name:'设备与连接',exact:true})).toBeVisible();
 await page.keyboard.press('Control+k');
 await palette.getByRole('option',{name:/配对新手机/}).click();
 await expect(page.getByRole('dialog').getByRole('heading',{name:'连接你的手机'})).toBeVisible();
 // A dialog that asks a question keeps the keyboard: the palette does not open over it.
 await page.keyboard.press('Control+k');
 await expect(palette).toHaveCount(0);
 await page.getByRole('button',{name:'关闭配对窗口'}).click();
});

test('pages turn and the state is read again from the keyboard',async({page})=>{
 await open(page);
 await page.keyboard.press('Control+3');
 await expect(page.getByRole('heading',{name:'更新与修复',exact:true})).toBeVisible();
 await page.keyboard.press('Control+4');
 await expect(page.getByRole('heading',{name:'偏好设置',exact:true})).toBeVisible();
 await expect(page.getByText('搜索并执行任何操作',{exact:true})).toBeVisible();
 const before=(await calls(page,'dashboard')).length;
 await page.keyboard.press('Control+r');
 await expect.poll(async()=>(await calls(page,'dashboard')).length).toBeGreaterThan(before);
 await expect(page.getByRole('heading',{name:'偏好设置',exact:true})).toBeVisible();
 await page.keyboard.press('Control+1');
 await expect(page.getByRole('heading',{name:'一切就绪，接着聊。'})).toBeVisible();
});

test('keeping the computer awake is a switch that is off until it is turned on',async({page})=>{
 await open(page);
 await page.getByRole('navigation').getByRole('button',{name:'设置',exact:true}).click();
 const awake=page.getByRole('switch',{name:'任务运行时保持电脑唤醒'});
 await expect(awake).toHaveAttribute('aria-checked','false');
 await awake.click();
 await expect(awake).toHaveAttribute('aria-checked','true');
 expect(await calls(page,'set_keep_awake')).toEqual([{cmd:'set_keep_awake',args:{enabled:true}}]);
 await page.getByRole('navigation').getByRole('button',{name:'概览',exact:true}).click();
 await expect(page.locator('.activity-awake')).toHaveText('任务运行时保持唤醒');
});

test('a computer that cannot be kept awake is not offered the switch',async({page})=>{
 await open(page,{platform:'macos',keepAwake:{supported:false,enabled:false,holding:false}});
 await page.getByRole('navigation').getByRole('button',{name:'设置',exact:true}).click();
 await expect(page.getByRole('heading',{name:'偏好设置',exact:true})).toBeVisible();
 await expect(page.getByRole('switch',{name:'任务运行时保持电脑唤醒'})).toHaveCount(0);
 await page.keyboard.press('Control+k');
 await expect(page.getByRole('dialog',{name:'命令面板'}).getByRole('option',{name:/保持唤醒/})).toHaveCount(0);
});

test('a narrow window keeps every entry by name and never scrolls sideways',async({page})=>{
 await open(page);
 await page.setViewportSize({width:620,height:700});
 const nav=page.getByRole('navigation',{name:'主导航'});
 await nav.getByRole('button',{name:'更新与修复',exact:true}).click();
 await expect(page.getByRole('heading',{name:'更新与修复',exact:true})).toBeVisible();
 expect(await page.evaluate(()=>{const main=document.querySelector('.app-main')!;return main.scrollWidth<=main.clientWidth&&document.documentElement.scrollWidth<=window.innerWidth})).toBe(true);
 expect((await page.locator('.app-sidebar').boundingBox())!.width).toBeLessThanOrEqual(72);
});

test('composition keys stay with the IME until the user confirms a command',async({page})=>{
 await open(page);
 await page.keyboard.press('Control+k');
 const input=page.locator('.palette input');
 await input.fill('唤醒');
 await expect(page.locator('#palette-awake')).toHaveAttribute('aria-selected','true');
 await input.dispatchEvent('keydown',{key:'Enter',isComposing:true});
 await input.dispatchEvent('keydown',{key:'Enter',keyCode:229});
 await input.dispatchEvent('keydown',{key:'Escape',isComposing:true});
 await input.dispatchEvent('keydown',{key:'3',ctrlKey:true,isComposing:true});
 await expect(input).toBeFocused();
 expect(await calls(page,'set_keep_awake')).toEqual([]);
 await page.keyboard.press('Enter');
 await expect.poll(()=>calls(page,'set_keep_awake')).toHaveLength(1);
});

test('a storage confirmation keeps the keyboard and Escape dismisses only it',async({page})=>{
 await open(page);
 await page.keyboard.press('Control+4');
 await page.locator('.storage-actions input').check();
 const clean=page.getByRole('button',{name:'清理所选',exact:true});
 await clean.click();
 const modal=page.getByRole('dialog',{name:'清理所选 Pocket 数据？'});
 await expect(modal.getByRole('button',{name:'取消'})).toBeFocused();
 const sidebar=await page.locator('.side-search').boundingBox();
 await page.mouse.click(sidebar!.x+10,sidebar!.y+10);
 await expect(page.getByRole('dialog')).toHaveCount(1);
 await page.keyboard.press('Tab');
 await expect(modal.getByRole('button',{name:'取消'})).toBeFocused();
 await page.keyboard.press('Control+k');
 await expect(page.getByRole('dialog')).toHaveCount(1);
 await page.keyboard.press('Control+2');
 await expect(modal).toBeVisible();
 await page.keyboard.press('Shift+Tab');
 await expect(modal.getByRole('button',{name:'确认清理'})).toBeFocused();
 await page.keyboard.press('Escape');
 await expect(modal).toHaveCount(0);
 await expect(clean).toBeFocused();
 expect(await calls(page,'assistant_storage_clean')).toEqual([]);
});

test('the last count and awake claim expire even when the next dashboard read fails',async({page})=>{
 await page.clock.install();
 await open(page,{keepAwake:{supported:true,enabled:true,holding:true}});
 await expect(page.locator('.activity-awake')).toHaveText('正在保持电脑唤醒');
 await page.evaluate(()=>{(window as any).fixture.failDashboard=true});
 await page.clock.fastForward(60_000);
 await expect(page.getByRole('alert').first()).toBeVisible();
 await expect(page.locator('.activity-strip')).toHaveCount(0);
 await expect(page.locator('.side-status')).not.toContainText('运行 2 个任务');
 await page.keyboard.press('Control+4');
 await expect(page.getByRole('switch',{name:'任务运行时保持电脑唤醒'})).toHaveAttribute('aria-checked','true');
 await expect(page.getByText('Codex 正在运行任务',{exact:false})).toHaveCount(0);
 await page.evaluate(()=>{(window as any).fixture.failDashboard=false});
 await page.keyboard.press('Control+r');
 await page.keyboard.press('Control+1');
 await expect(page.locator('.activity-awake')).toHaveText('正在保持电脑唤醒');
});

test('page changes start at the top and a wizard issue opens diagnostics',async({page})=>{
 await open(page,{issues:[{stage:'routes',code:'route_error',message:'线路失败',operationId:'fixture'}]});
 await page.setViewportSize({width:1024,height:675});
 await page.keyboard.press('Control+4');
 await page.locator('.storage-panel').scrollIntoViewIfNeeded();
 const scroll=()=>page.locator('.app-main').evaluate(e=>e.scrollTop);
 expect(await scroll()).toBeGreaterThan(0);
 await page.keyboard.press('Control+2');
 await expect(page.getByRole('heading',{name:'设备与连接',exact:true})).toBeInViewport();
 expect(await scroll()).toBe(0);
 await page.keyboard.press('Control+1');
 await page.getByRole('button',{name:'更换连接方式',exact:true}).click();
 await expect(page.locator('.wizard-heading')).toBeVisible();
 await page.getByRole('button',{name:'查看诊断',exact:true}).click();
 await expect(page.locator('.wizard-heading')).toHaveCount(0);
 await expect(page.getByRole('heading',{name:'更新与修复',exact:true})).toBeInViewport();
});

test('palette exposes login actions and device removal keeps the device confirmation',async({page})=>{
 await open(page);
 const search=async(query:string)=>{
  await page.keyboard.press('Control+k');
  await page.locator('.palette input').fill(query);
 };
 await search('启动');
 await page.locator('#palette-startup').click();
 await expect.poll(()=>calls(page,'set_startup')).toEqual([{cmd:'set_startup',args:{enabled:false}}]);
 await search('check startup');
 await page.keyboard.press('Enter');
 await expect.poll(()=>calls(page,'check_startup')).toHaveLength(1);
 await search('移除');
 await page.getByRole('option',{name:/移除设备：测试手机/}).click();
 await expect(page.getByRole('dialog')).toContainText('测试手机');
 expect(await calls(page,'revoke_device')).toHaveLength(0);
 await page.keyboard.press('Escape');
 await search('revoke');
 await page.keyboard.press('Enter');
 await page.getByRole('dialog').getByRole('button',{name:'移除设备'}).click();
 await expect.poll(()=>calls(page,'revoke_device')).toEqual([{cmd:'revoke_device',args:{id:'phone'}}]);
});

test('commands for forms open the right section without applying changes',async({page})=>{
 await open(page);
 for(const [query,selector] of [['清理','.storage-panel'],['防火墙','.route-panel'],['固定域名','.external-connection[open]'],['ssh','.relay-setup[open]'],['安装记录','.diagnostic-disclosure[open]']]){
  await page.keyboard.press('Control+k');
  await page.locator('.palette input').fill(query);
  await page.keyboard.press('Enter');
  await expect(page.locator(selector)).toBeInViewport();
 }
 expect(await page.evaluate(()=>(window as any).calls.map((c:any)=>c.cmd).filter((cmd:string)=>!['dashboard','assistant_storage_read','detect_lan'].includes(cmd)))).toEqual([]);
});
