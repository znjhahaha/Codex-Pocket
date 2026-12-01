import {test,expect} from '@playwright/test';

test('macOS approval opens system settings and requires fresh registration evidence',async({page},info)=>{
 await page.addInitScript(()=>{
  const w=window as any;w.approval=true;w.loginCalls=[];
  w.__TAURI_INTERNALS__={invoke:async(command:string)=>{
   if(command==='dashboard')return {platform:'macos',computerName:'Mac fixture',desired:false,version:'1.0.0',startup:!w.approval,startupStatus:w.approval?'requires_approval':'known',supervisor:{phase:'stopped',updatedAt:0,failures:0},relay:{state:'stopped',host:''},devices:[],processes:[],updates:{provider:'sparkle',automatic:true,phase:'idle',downloadedBytes:0,totalBytes:0}};
   if(command==='open_login_settings'){w.loginCalls.push(command);return;}
   if(command==='check_startup'){w.loginCalls.push(command);w.approval=false;return true;}
   if(command==='assistant_storage_read')return {root:'/Users/fixture/Library/Application Support/CodexPocket',defaultFolder:'/Users/fixture/Pocket',cache:{count:0,fileBytes:0,diskBytes:0,canClean:false,blockedReason:null},sharedDatabase:{fileBytes:0,diskBytes:0},conversations:[],nativeHistoryRetained:true};
   if(command==='detect_lan')return [];
   throw Error('Unexpected command '+command);
  }};
 });
 await page.goto('/');
 await page.getByRole('navigation').getByRole('button',{name:'设置',exact:true}).click();
 await expect(page.getByText('请在系统设置的登录项中允许 Codex Pocket，随后重新核验。手动连接可继续')).toBeVisible();
 const toggle=page.getByRole('switch',{name:'登录后自动运行'});
 await expect(toggle).not.toBeChecked();await expect(toggle).toBeDisabled();
 await page.getByRole('button',{name:'打开登录项设置'}).click();
 await expect(toggle).not.toBeChecked();
 await page.screenshot({path:info.outputPath('macos-login-approval.png'),fullPage:true,animations:'disabled'});
 await page.getByRole('button',{name:'核验登录任务'}).click();
 await expect(toggle).toBeEnabled();await expect(toggle).toBeChecked();
 await expect(page.getByRole('button',{name:'打开登录项设置'})).toHaveCount(0);
 expect(await page.evaluate(()=>(window as any).loginCalls)).toEqual(['open_login_settings','check_startup']);
 await page.getByRole('navigation').getByRole('button',{name:'更新与修复',exact:true}).click();
 await expect(page.getByRole('button',{name:'检查更新',exact:true})).toBeVisible();
 await expect(page.getByRole('button',{name:'重启并更新',exact:true})).toHaveCount(0);
 await page.screenshot({path:info.outputPath('macos-updates.png'),fullPage:true,animations:'disabled'});
});
