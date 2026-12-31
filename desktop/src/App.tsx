import {useCallback,useEffect,useLayoutEffect,useRef,useState} from 'react';
import {flushSync} from 'react-dom';
import {listen} from '@tauri-apps/api/event';
import {RuntimeReadinessPanel,UpdatesPanel,assistantPreparationMessage} from './ManagementPanels';
import {InstallationPanel} from './InstallationPanel';
import {StartupFailurePanel} from './StartupFailurePanel';
import {StartupControl,startupDescription} from './StartupControl';
import {BackgroundFailureDetails} from './BackgroundFailureDetails';
import {UpgradeRecoveryPanel} from './UpgradeRecoveryPanel';
import {upgradeRecovery,recoveryBlocksMutations} from './upgradeRecovery';
import {ConnectionSettings} from './ConnectionSettings';
import {ConnectionWizard} from './ConnectionWizard';
import {StorageManagementPanel} from './StorageManagementPanel';
import {TeamsPanel} from './TeamsPanel';
import {HistoryPanel} from './HistoryPanel';
import {CommandPalette,type PaletteCommand} from './CommandPalette';
import {composing,shortcutFor} from './paletteCommands';
import {ActionTile,Button,Keys,PocketMark,Section,SettingRow,Status,useModalKeyboard} from './ui';
import type {ConnectionMethod} from './connectionGuide';
import {invoke} from '@tauri-apps/api/core';
import {QRCodeSVG} from 'qrcode.react';
import {ArrowDownToLine,ChatBubbleOutline,Check,CheckCheck,ChevronRight,Command,Computer,Description,FolderOpen,Info,Link2,LoaderCircle,Monitor,Moon,PlayCircle,Plus,Power,QrCodeScanner,RefreshCw,Search,ShieldCheck,Smartphone,Sun,Settings,Unplug,Users,Wifi,X,type PocketIcon} from './PocketIcons';
import {health,connectionReady,pairingComplete,remainingSeconds,operationError,operationDetails,diagnosticRuntimeStatus,activitySummary,currentActivity,type OperationError,type Pairing,type Snapshot,type Theme} from './domain';

type Page='overview'|'devices'|'teams'|'history'|'diagnosis'|'settings';
const pages:{id:Page;label:string;icon:PocketIcon;keywords:string}[]=[
 {id:'overview',label:'概览',icon:Monitor,keywords:'overview home 首页 状态 连接'},
 {id:'devices',label:'设备与连接',icon:Smartphone,keywords:'devices 手机 线路 网络 局域网 中转'},
 {id:'teams',label:'小组',icon:Users,keywords:'teams members agents 成员 分工 前端 后端 协作 多 agent'},
 {id:'history',label:'历史会话',icon:ChatBubbleOutline,keywords:'history import sessions claude 导入 历史 会话 命令行'},
 {id:'diagnosis',label:'更新与修复',icon:RefreshCw,keywords:'update 诊断 修复 版本 升级'},
 {id:'settings',label:'设置',icon:Settings,keywords:'settings 偏好 主题 开机 存储 快捷键'},
];
/** The pages by their number key. The four that were there keep theirs; those added since take the next. */
const numbered:Page[]=['overview','devices','diagnosis','settings','teams','history'];
const initial:Snapshot={computerName:'此电脑',desired:false,supervisor:{phase:'unknown',updatedAt:0,failures:0},relay:{state:'unknown',host:''},devices:[],processes:[],version:'0.6.0',startup:false};
const labels:Record<string,string>={connected:'已连接',reconnecting:'正在连接',stopped:'已暂停',stopping:'正在暂停远控',waiting_restart:'等待重启生效',unavailable:'助手未响应',starting:'正在启动',connecting:'连接中',failed:'连接需要处理',setup_required:'先设置连接方式',ready:'线路已就绪'};
/** How long a pairing code lasts, for the bar under it. A code that lasts longer only starts with a full bar. */
const pairingSeconds=300;
function reportedVersion(value?:string){const version=value?.trim();return version&&version.toLowerCase()!=='unknown'?version:'未报告'}
interface NoticeAction {label:string;run:()=>void}

export default function App(){
 const[page,setPage]=useState<Page>('overview'),[data,setData]=useState(initial),[loaded,setLoaded]=useState(false),[theme,setTheme]=useState<Theme>(()=>{const v=localStorage.getItem('pocket.theme');return v==='light'||v==='dark'?v:'system'}),[now,setNow]=useState(Date.now()/1000),[busy,setBusy]=useState(false),[error,setError]=useState<OperationError|null>(null),[notice,setNotice]=useState(''),[pair,setPair]=useState<Pairing|null>(null),[revoke,setRevoke]=useState<string|null>(null),[stop,setStop]=useState(false);
 const [wizard,setWizard]=useState(false),[advanced,setAdvanced]=useState(false);
 const [remotePending,setRemotePending]=useState<boolean|null>(null);
 const [palette,setPalette]=useState(false),[noticeAction,setNoticeAction]=useState<NoticeAction|null>(null);
 // A notice says one thing at a time: a new one never keeps the button of the one before it.
 const say=(text:string,next?:NoticeAction)=>{setNotice(text);setNoticeAction(next||null)};
 const recovery=upgradeRecovery(data,now),recoveryLocked=loaded&&recoveryBlocksMutations(data,now);
 useEffect(()=>{if(remotePending===null)return;const phase=data.connection?.phase;
  if(data.desired===remotePending&&((!remotePending&&phase==='stopped')||(remotePending&&!recoveryBlocksMutations(data,now)&&connectionReady(data,now)))){
   say(remotePending?'连接助手已核验':'远程连接已暂停');setRemotePending(null);
  }else if(remotePending&&recovery.kind==='recovered'){
   say('后台已恢复并核验，手机连接状态仍需单独确认');setRemotePending(null);
  }else if(remotePending&&recovery.kind==='retry_exhausted'){
   say('自动重试已用尽，后台仍未通过核验');setRemotePending(null);
  }else if(phase==='waiting_restart'&&!recovery.upgradeHistorical&&!['current','bridge','recovered','retry_waiting','retry_starting'].includes(recovery.kind)) {say('当前助手需要重启后才能应用此设置，请在任务结束后运行新版 Pocket 安装包并核验');setRemotePending(null)}
 },[remotePending,data,now,recovery.kind]);
 const inFlight=useRef<Promise<Snapshot|null>|null>(null),alive=useRef(true),busyRef=useRef(false);
 const pairMethod=useRef<ConnectionMethod|undefined>(undefined),pairGeneration=useRef(0);
 const dataRef=useRef(data);dataRef.current=data;
 const refresh=useCallback(():Promise<Snapshot|null>=>{if(inFlight.current)return inFlight.current;const pending=(async()=>{try{const value=await invoke<Snapshot>('dashboard');if(alive.current){setData(value);dataRef.current=value;setLoaded(true)}return value}catch(e){if(alive.current)setError(operationError(e));return null}})();inFlight.current=pending;void pending.finally(()=>{if(inFlight.current===pending)inFlight.current=null});return pending},[]);
 useEffect(()=>{alive.current=true;void refresh();const poll=setInterval(()=>void refresh(),5000),tick=setInterval(()=>setNow(Date.now()/1000),1000);return()=>{alive.current=false;clearInterval(poll);clearInterval(tick)}},[refresh]);
 useLayoutEffect(()=>{const media=matchMedia('(prefers-color-scheme: dark)');const apply=()=>{document.documentElement.dataset.theme=theme==='system'?(media.matches?'dark':'light'):theme};apply();media.addEventListener('change',apply);localStorage.setItem('pocket.theme',theme);return()=>media.removeEventListener('change',apply)},[theme]);
 // The two looks cross-fade where the window can do that; elsewhere, and with motion turned down, the change is at once.
 const chooseTheme=(next:Theme)=>{
  const transition=(document as Document&{startViewTransition?:(update:()=>void)=>unknown}).startViewTransition;
  if(!transition||matchMedia('(prefers-reduced-motion: reduce)').matches){setTheme(next);return}
  transition.call(document,()=>flushSync(()=>setTheme(next)));
 };
 const go=(next:Page)=>{pairGeneration.current++;setWizard(false);setPage(next)};
 // Multi-step actions keep their own forms, preflight and confirmation on the destination page.
 const showSection=(next:Page,selector:string)=>()=>{
  flushSync(()=>go(next));
  const section=document.querySelector<HTMLElement>(selector);
  if(!section)return;
  if(section instanceof HTMLDetailsElement)section.open=true;
  section.scrollIntoView({block:'start'});
  section.querySelector<HTMLElement>('summary,button:not(:disabled),select:not(:disabled),input:not(:disabled)')?.focus({preventScroll:true});
 };
 const openWizard=()=>{setError(null);setWizard(true)};
 const modalOpen=!!pair||!!revoke||stop;
 const pairDialog=useModalKeyboard(!!pair,()=>{pairGeneration.current++;setPair(null)});
 const confirmDialog=useModalKeyboard(!!revoke||stop,()=>{setRevoke(null);setStop(false)});
 useEffect(()=>{const listener=(e:KeyboardEvent)=>{
   if(composing(e)||e.defaultPrevented)return;
   if(e.key==='Escape'){pairGeneration.current++;setWizard(false);return}
   const target=e.target as HTMLElement|null;
   const shortcut=shortcutFor(e,!!target&&(['INPUT','TEXTAREA','SELECT'].includes(target.tagName)||target.isContentEditable)&&!target.closest('.palette'));
   if(!shortcut)return;
   e.preventDefault();
   if(shortcut.kind==='palette')setPalette(open=>!open);
   else if(shortcut.kind==='page'){setPalette(false);go(numbered[shortcut.index])}
   else void refresh();
  };window.addEventListener('keydown',listener);return()=>window.removeEventListener('keydown',listener)},[refresh]);
 useEffect(()=>{if(!('__TAURI_EVENT_PLUGIN_INTERNALS__' in window))return;const pending=listen<string>('pocket-action',event=>{if(event.payload==='codex')void action(async()=>{await invoke('open_codex')});if(event.payload==='pair')void beginPair();if(event.payload==='pause')setStop(true);if(event.payload==='resume'){setPage('overview');openWizard()}});return()=>{void pending.then(unlisten=>unlisten())}},[]);
 useEffect(()=>{if(modalOpen)setPalette(false)},[modalOpen]);
 const action=async(fn:()=>Promise<void>)=>{if(busyRef.current)return;busyRef.current=true;setBusy(true);setError(null);say('');setRemotePending(null);try{await fn();await refresh()}catch(e){setError(operationError(e))}finally{busyRef.current=false;setBusy(false)}};
 const toggle=(enabled:boolean)=>void action(async()=>{await invoke('set_remote',{enabled});setStop(false);setRemotePending(enabled);say(enabled?'正在启动连接助手':'暂停请求已保存，正在等待电脑助手确认')});
 const recover=()=>void action(async()=>{
  const expected=upgradeRecovery(dataRef.current,Date.now()/1000).action,readWasPending=!!inFlight.current;
  const first=await refresh(),latest=readWasPending?await refresh():first;
  const current=latest&&upgradeRecovery(latest,Date.now()/1000);
  if(!expected||current?.action!==expected)throw {code:'recovery_state_changed',stage:'recovery',message:'后台状态已变化，请查看最新提示后再操作。',retryable:false,operationId:''};
  if(expected==='request_upgrade'){await invoke('request_upgrade');say('更新检查请求已保存，正在等待后台核验')}
  else{await invoke('set_remote',{enabled:true});setRemotePending(true);say('重试请求已保存，正在等待后台核验')}
 });
 const beginPair=async(method?:ConnectionMethod)=>{if(busyRef.current)return;if(recoveryBlocksMutations(dataRef.current,Date.now()/1000)){setPage('overview');return}if((!method&&!pair&&dataRef.current.devices.filter(d=>!d.revoked).length===0)||!connectionReady(dataRef.current,Date.now()/1000,method)){setWizard(true);setError(null);return}const pairId=pairGeneration.current;await action(async()=>{const latest=await refresh();if(pairId!==pairGeneration.current)return;if(!latest||recoveryBlocksMutations(latest,Date.now()/1000)||!connectionReady(latest,Date.now()/1000,method)){setWizard(true);throw {code:'route_not_ready',stage:'routes',message:'线路尚未就绪，请先完成连接引导。',retryable:true,operationId:''}}const value=await invoke<Pairing>('pair_device');if(pairId===pairGeneration.current){pairMethod.current=method;setPair(value)}})};
 const exportLogs=()=>void action(async()=>{
  const path=await invoke<string>('export_diagnostics');
  say(`诊断已保存：${path}`,{label:'打开所在文件夹',run:()=>void invoke('reveal_diagnostics',{path}).catch(e=>setError(operationError(e)))});
 });
 const checkUpdates=()=>void action(async()=>{await invoke('check_updates')});
 const checkStartup=()=>void action(async()=>{await invoke('check_startup')});
 const toggleStartup=()=>void action(async()=>{await invoke('set_startup',{enabled:!data.startup})});
 const loginSettings=()=>void action(async()=>{await invoke('open_login_settings')});
 const repairAssistant=()=>void action(async()=>{await invoke('repair_assistant')});
 const setAutomatic=(enabled:boolean)=>void action(async()=>{await invoke('set_automatic_updates',{enabled})});
 const toggleAwake=()=>void action(async()=>{await invoke('set_keep_awake',{enabled:!data.keepAwake?.enabled})});
 const openCodex=()=>void action(async()=>{await invoke('open_codex')});
 const state=loaded?health(data,now):'unavailable',online=state==='connected',running=data.desired&&diagnosticRuntimeStatus(data,'helper',now).good;
 const ready=connectionReady(data,now);
 const currentError=error||data.issues?.[0];
 const pairDone=pair?pairingComplete(pair,data.devices):false,seconds=pair?remainingSeconds(pair.expiresAt,now):0;
 const locked=busy||!loaded||recoveryLocked;
 const startupKnown=data.startupStatus==='known'&&typeof data.startup==='boolean';
 const assistantLocked=locked||data.assistantReadiness?.ready===true;
 const statusLabel=loaded?(recoveryLocked?(recovery.tone==='progress'?'更新处理中':'后台状态待处理'):labels[state]):'正在读取状态';
 const tone=!loaded?'wait':recoveryLocked?(recovery.tone==='progress'?'wait':'attention'):online?'online':ready?'ready':state==='stopped'?'paused':['failed','unavailable','setup_required'].includes(state)?'attention':'wait';
 const activity=activitySummary(currentActivity(data,now));
 const keepAwake=data.keepAwake;
 const holding=activity.running&&keepAwake?.holding===true;
 const updatePhase=data.updates?.phase||'';
 const updateHint=({checking:'正在核验',downloading:'正在下载',staged:'已下载，等待安装',waiting_idle:'等待任务空闲',current:'已是当前版本',failed:'需要处理'} as Record<string,string>)[updatePhase]||(data.updates?.automatic?'后台每小时自动检查':'手动检查');
 const routeKinds=data.routes?.routes?.map(r=>r.kind)||[];
 const methodHint=[routeKinds.includes('lan')&&'局域网',routeKinds.includes('cloudflare')&&'Cloudflare',routeKinds.includes('relay')&&'中转'].filter(Boolean).join(' · ')||'尚未设置';
 const needsCare=!!data.issues?.length||(loaded&&recovery.visible&&recovery.tone==='attention')||['staged','waiting_idle','waiting_cold_start','failed'].includes(updatePhase);
 // Built only while the palette is open, and anew on every pass: each entry acts on what is true now.
 const commands:PaletteCommand[]=!palette?[]:[
  ...pages.map(p=>({id:`page-${p.id}`,group:'前往',title:p.label,keywords:p.keywords,icon:p.icon,shortcut:`Ctrl ${numbered.indexOf(p.id)+1}`,run:()=>go(p.id)})),
  {id:'pair',group:'操作',title:'配对新手机',hint:'生成配对二维码',keywords:'pair qr 扫码 添加设备 连接新设备',icon:QrCodeScanner,disabled:locked,run:()=>void beginPair()},
  {id:'codex',group:'操作',title:'打开 Codex 桌面',keywords:'open codex 桌面',icon:Command,disabled:busy,run:openCodex},
  {id:'remote',group:'操作',title:data.desired?'暂停远程连接':'开启远程连接',hint:data.desired?'手机暂时无法连接，Codex 任务继续运行':'按连接引导开启',keywords:'pause resume 暂停 恢复 开启 远控',icon:data.desired?Unplug:Power,disabled:busy||!loaded||(!data.desired&&recoveryLocked),run:()=>data.desired?setStop(true):openWizard()},
  {id:'method',group:'操作',title:'更换连接方式',hint:methodHint,keywords:'wizard 引导 局域网 cloudflare 中转 线路',icon:Wifi,disabled:locked,run:openWizard},
  {id:'refresh',group:'操作',title:'刷新状态',keywords:'refresh reload 重新读取',icon:RefreshCw,shortcut:'Ctrl R',run:()=>void refresh()},
  {id:'updates',group:'操作',title:'检查更新',hint:updateHint,keywords:'update 升级 版本 下载',icon:ArrowDownToLine,disabled:busy,run:()=>{go('diagnosis');checkUpdates()}},
  {id:'export',group:'操作',title:'导出诊断',hint:'只含运行状态，不含聊天内容与密钥',keywords:'diagnostics 日志 log 排查',icon:Description,disabled:busy||!loaded,run:exportLogs},
  ...(keepAwake?.supported?[{id:'awake',group:'操作',title:keepAwake.enabled?'关闭任务运行时保持唤醒':'开启任务运行时保持唤醒',hint:'Codex 有任务在运行时不让电脑睡眠',keywords:'awake sleep 睡眠 休眠 唤醒 电源',icon:PlayCircle,disabled:locked,run:toggleAwake}]:[]),
  ...(noticeAction?[{id:'reveal',group:'操作',title:noticeAction.label,keywords:'reveal diagnostics folder 诊断 文件夹',icon:FolderOpen,run:noticeAction.run}]:[]),
  {id:'startup-check',group:'运行方式',title:'核验登录任务',keywords:'check startup login 启动 开机 自启',icon:CheckCheck,disabled:locked||data.startupStatus==='pending',run:()=>{go('settings');checkStartup()}},
  {id:'startup',group:'运行方式',title:(startupKnown?(data.startup?'关闭':'开启'):'')+'登录后自动运行',keywords:'startup login 开机 自启动',icon:Power,disabled:locked||!startupKnown,run:()=>{go('settings');toggleStartup()}},
  ...(data.platform==='macos'&&data.startupStatus==='requires_approval'?[{id:'login-settings',group:'运行方式',title:'打开登录项设置',keywords:'login settings startup 启动 系统设置',icon:Settings,disabled:locked,run:loginSettings}]:[]),
  {id:'storage',group:'运行方式',title:'管理存储与清理缓存',keywords:'storage cache clean delete 刷新占用 清理所选 对话资料',icon:FolderOpen,run:showSection('settings','.storage-panel')},
  ...data.devices.filter(device=>!device.revoked).map(device=>({id:'revoke-'+device.id,group:'设备与连接',title:'移除设备：'+(device.name||'手机'),keywords:'remove revoke device phone 取消授权 解绑 手机',icon:Unplug,disabled:busy,run:()=>setRevoke(device.id)})),
  {id:'routes',group:'设备与连接',title:'设置连接线路',keywords:'route network lan firewall session 高级连接设置 局域网 地址 保存线路 防火墙 默认会话来源',icon:Wifi,run:showSection('devices','.route-panel')},
  {id:'cloudflare',group:'设备与连接',title:'配置 Cloudflare 外网连接',keywords:'tunnel domain account public token 临时公网连接 固定域名 账户 读取域名 启用 关闭 删除 固定连接',icon:Link2,run:showSection('devices','.route-panel .external-connection')},
  {id:'relay',group:'设备与连接',title:'自有服务器 · SSH 部署',keywords:'relay deploy export rollback 服务器 中转 检查 导出 启用 回滚',icon:Computer,run:showSection('devices','.route-panel .relay-setup')},
  {id:'details',group:'更新与修复',title:'查看诊断详情',keywords:'diagnostics installation repair 安装与运行版本 安装记录 快捷方式 修复安装集成 运行环境',icon:Info,run:showSection('diagnosis','.diagnostic-disclosure')},
  {id:'assistant',group:'更新与修复',title:'重新准备助理',keywords:'assistant repair 助手 恢复',icon:Computer,disabled:assistantLocked,run:()=>{go('diagnosis');repairAssistant()}},
  ...(recovery.action?[{id:'recover',group:'更新与修复',title:recovery.actionLabel!,keywords:'recovery retry upgrade 后台恢复 检查安全交接 重试',icon:RefreshCw,disabled:busy,run:recover}]:[]),
  ...(data.updates?[{id:'automatic',group:'更新与修复',title:(data.updates.automatic?'关闭':'开启')+(data.updates.provider==='sparkle'?'自动检查更新':'自动下载与更新'),keywords:'automatic updates 自动更新',icon:ArrowDownToLine,disabled:busy||(data.updates.provider==='sparkle'&&updatePhase==='unavailable'),run:()=>{go('diagnosis');setAutomatic(!data.updates!.automatic)}}]:[]),
  ...(data.updates?.operationId?[{id:'restart',group:'更新与修复',title:'查看重启更新进度',keywords:'restart update 重启并更新 版本 下载',icon:RefreshCw,run:showSection('diagnosis','.updates-panel')}]:[]),
  {id:'theme-light',group:'外观',title:'浅色主题',keywords:'theme light 外观 白',icon:Sun,run:()=>chooseTheme('light')},
  {id:'theme-dark',group:'外观',title:'深色主题',keywords:'theme dark 外观 黑 夜间',icon:Moon,run:()=>chooseTheme('dark')},
  {id:'theme-system',group:'外观',title:'主题跟随系统',keywords:'theme system auto 自动 外观',icon:Monitor,run:()=>chooseTheme('system')},
 ];
 const dark=document.documentElement.dataset.theme==='dark';
 return <div className="app-shell">
  <aside className="app-sidebar">
   <a className="brand" href="#" onClick={e=>{e.preventDefault();go('overview')}} aria-label="Codex Pocket 首页"><span className="app-icon"><PocketMark size={29}/></span><span>Pocket<small>for Codex</small></span></a>
   <nav aria-label="主导航" style={{'--at':pages.findIndex(p=>p.id===page)} as React.CSSProperties}>
    <span className="nav-pill" aria-hidden="true"/>
    {pages.map(p=><button key={p.id} onClick={()=>go(p.id)} className={`${p.id===page?'active':''}${p.id==='diagnosis'&&needsCare?' attention':''}`} aria-current={page===p.id?'page':undefined} data-count={p.id==='devices'&&data.devices.length?data.devices.length:undefined}><p.icon size={17}/><span className="nav-label">{p.label}</span></button>)}
   </nav>
   <div className="side-fill"/>
   <div className={`side-status ${tone}`} title={`${statusLabel} · ${data.computerName}`}><i/><span><strong>{statusLabel}</strong><small>{activity.running?activity.line:data.computerName}</small></span></div>
   <div className="side-tools">
    <button className="side-search" aria-label="打开命令面板" aria-keyshortcuts="Control+K" onClick={()=>setPalette(true)}><Search size={16}/><span>搜索操作</span><Keys combo="Ctrl K"/></button>
    <button className="icon-button theme-toggle" aria-label="切换明暗主题" onClick={()=>chooseTheme(dark?'light':'dark')}>{dark?<Sun size={18}/>:<Moon size={18}/>}</button>
   </div>
  </aside>
  <div className="app-main" key={wizard?'wizard':page}>
  <main className="page">
   {currentError&&<div className="notice error" role="alert"><Info size={18}/><span>{currentError.message}<small className="error-stage">{operationDetails(currentError)}</small></span><button onClick={()=>{go('diagnosis');void refresh()}}>查看诊断</button>{error&&<button aria-label="关闭操作错误" onClick={()=>setError(null)}><X size={16}/></button>}</div>}
   {notice&&<div className="notice" role="status"><Check size={18}/><span>{notice}</span>{noticeAction&&<button className="notice-action" onClick={noticeAction.run}><FolderOpen size={15}/>{noticeAction.label}</button>}<button aria-label="关闭通知" onClick={()=>say('')}><X size={16}/></button></div>}
   {wizard?<ConnectionWizard data={data} now={now} busy={locked} action={action} refresh={refresh} onExit={()=>{pairGeneration.current++;setWizard(false)}} onPair={beginPair}/>:page==='overview'?<>
    {loaded&&<UpgradeRecoveryPanel snapshot={data} now={now} busy={busy} onAction={recover} onRefresh={()=>void refresh()} onDiagnostics={()=>setPage('diagnosis')}/>}
    {loaded&&data.devices.length===0&&<section className="first-run"><span className="eyebrow">开始使用 · 01 — 04</span><h2>把电脑上的工作，带到手机。</h2><ol><li><strong>公网可选</strong><span>局域网自动连接，公网可选</span></li><li><strong>配置并验证</strong><span>确认线路和电脑助手就绪</span></li><li><strong>打开 Codex</strong><span>默认跟随桌面会话</span></li><li><strong>扫码配对</strong><span>在手机上授权此电脑</span></li></ol></section>}
    <div className="overview-heading"><div className="computer-chip"><Monitor size={15}/>{data.computerName}<span>此电脑</span></div><button className="refresh-button" onClick={()=>void refresh()} aria-label="刷新连接状态" aria-keyshortcuts="Control+R"><RefreshCw size={15}/>刷新状态</button></div>
    <div className={`connection-focus ${tone}`}>
     <div className={`connection-symbol ${online?'online':''}`}><Link2 size={28} strokeWidth={1.7}/></div>
     <div><div className="status-caption"><i className={online?'online-dot':''}/>{statusLabel}</div>
      <h1>{loaded&&recoveryLocked?recovery.title:online?'一切就绪，接着聊。':ready?'电脑已就绪，连接手机。':state==='setup_required'?'设置自动连接。':state==='stopped'?'连接，随时开始。':state==='failed'?'连接需要检查。':state==='starting'?'正在启动连接助手。':'正在恢复你的连接。'}</h1>
      <p>{loaded&&recoveryLocked?recovery.description:online?'手机和电脑，共享同一段 Codex 对话。':ready?'连接线路已准备好，请在手机上扫码配对。':state==='setup_required'?'点击连接，按提示完成线路设置后再扫码。':state==='stopped'?'按提示设置连接，即可在手机上继续工作。':'你的对话仍在电脑上。连接恢复后会自动同步。'}</p></div>
     <div className="focus-action">{data.desired&&<Button disabled={busy} onClick={()=>setStop(true)}>暂停连接</Button>}<Button icon={online||ready?Plus:Power} primary disabled={locked} onClick={online||ready?()=>void beginPair():openWizard}>{(online||ready)&&data.devices.length>0?'连接新设备':'开启连接'}</Button></div>
    </div>
    {activity.known&&<div className={`activity-strip${activity.running?' running':''}`}><i/><span>{activity.line}</span>{activity.waiting&&<span className="activity-waiting">{activity.waiting}</span>}{keepAwake?.enabled&&<span className="activity-awake" title="可在“设置 › 运行方式”中关闭">{holding?'正在保持电脑唤醒':'任务运行时保持唤醒'}</span>}</div>}
    <div className="quick-actions" role="group" aria-label="快捷操作">
     <ActionTile icon={Command} title="打开 Codex" hint="回到电脑上的对话" disabled={busy} onClick={openCodex}/>
     <ActionTile icon={Wifi} title="更换连接方式" hint={methodHint} disabled={locked} onClick={openWizard}/>
     <ActionTile icon={ArrowDownToLine} title="检查更新" hint={updateHint} disabled={busy} onClick={()=>{go('diagnosis');checkUpdates()}}/>
     <ActionTile icon={Description} title="导出诊断" hint="不含聊天内容与密钥" disabled={busy||!loaded} onClick={exportLogs}/>
    </div>
    <div className="overview-grid">
     <Section title="连接线路" action={<button className="text-link" onClick={()=>setPage('diagnosis')}>查看详情<ChevronRight size={15}/></button>}>
      <div className="connection-map"><div className="endpoint"><div className="machine-visual"><div className="screen-outline"><PocketMark size={30}/><span/></div><div className="screen-stand"/></div><strong>{data.computerName}</strong><span>{data.platform==='macos'?'macOS':'Windows'}</span></div><div className={`link-line ${online?'live':''}`}><span className="encrypted-tag"><ShieldCheck size={15}/>端到端加密</span><div className="line-track"><i/><i/><i/></div><span className="line-caption">{online?'手机已连接':ready?'线路已就绪':'等待连接'}</span></div><div className="endpoint"><div className="phone-visual"><div className="phone-outline"><span/><div className="mini-message"/><div className="mini-message short"/><div className="mini-input"/></div></div><strong>手机端</strong><span>Codex Pocket</span></div></div>
      <div className="connection-facts"><span><i className={running?'online-dot':''}/>电脑助手<strong>{running?'运行中':'未运行'}</strong></span><span><i className={ready?'online-dot':''}/>连接线路<strong>{online?'已连接':ready?'已就绪':'待连接'}</strong></span></div>
     </Section>
     <Section title="已配对设备" action={<span className="count">{data.devices.length}</span>}>
      <div className="device-list">{data.devices.length?data.devices.slice(0,3).map(d=><button className="device-item" key={d.id} onClick={()=>setPage('devices')}><span className="phone-tile"><Smartphone size={24} strokeWidth={1.5}/></span><span><strong>{d.name||'手机'}</strong><small>已授权访问</small></span><ChevronRight size={17}/></button>):<div className="empty-devices"><Smartphone size={27}/><strong>连接你的第一台手机</strong><p>扫码配对，随时继续。</p></div>}<button className="add-device" disabled={locked} onClick={()=>void beginPair()}><Plus size={18}/>添加设备</button></div>
     </Section>
    </div>
    <details className="advanced-connection" open={advanced||undefined} onToggle={e=>setAdvanced(e.currentTarget.open)}><summary>高级连接设置</summary>{advanced&&<ConnectionSettings data={data} busy={locked} action={action}/>}</details>
    <RuntimeReadinessPanel readiness={data.runtimeReadiness} now={now}/>
    <Section title="Pocket 已接入的运行时" action={<span className="subtle">{data.processes.filter(p=>p.state==='在线').length} 个在线</span>}><div className="runtime-list">{data.processes.length?data.processes.map((p,i)=><div className="runtime" key={i}><span className="runtime-icon"><Command size={20}/></span><div><strong>{p.role==='agentHost'?(p.agentName||'其他 Agent'):p.role==='managedHost'?'电脑助理':p.name==='desktop'?'Codex 桌面':'Codex CLI'}</strong><p>{p.role==='agentHost'?'手机发起的对话 · 独立宿主连接':p.role==='managedHost'?'助理任务 · 独立宿主连接':`${p.name==='desktop'?'桌面应用中的会话':'终端中的会话'} · Bridge ${reportedVersion(p.bridgeVersion)}`} · Helper {reportedVersion(p.helperVersion||data.helperVersion)}{p.bridgeUpdatePending?' · 重开此运行环境后更新':''}</p></div><Status good={p.state==='在线'}>{p.state}</Status></div>):<div className="empty-line">当前没有通过 Pocket 核验的会话连接。官方桌面的运行状态见上方「Codex 接入」。</div>}</div></Section>
   </>:<><div className="page-heading"><div><h1>{page==='devices'?'设备与连接':page==='teams'?'小组':page==='history'?'历史会话':page==='diagnosis'?'更新与修复':'偏好设置'}</h1><p>{page==='devices'?'管理可以连接这台电脑的手机。':page==='teams'?'一条对话里的多个成员：谁在做什么，各自的分工。':page==='history'?'把智能体在命令行里的会话导入 Pocket，在手机上接着聊。':page==='diagnosis'?'查看更新进度，恢复后台与助理。':'让 Pocket 按你的习惯运行。'}</p></div>{page==='devices'?<Button icon={Plus} primary onClick={()=>void beginPair()} disabled={locked}>添加设备</Button>:page==='diagnosis'?<Button icon={RefreshCw} onClick={()=>void refresh()}>重新检查</Button>:null}</div>
   {page==='devices'&&<><Section title="已授权设备" action={<span className="count">{data.devices.length}</span>}><div className="settings-list">{data.devices.length?data.devices.map(d=><SettingRow key={d.id} icon={Smartphone} title={d.name||'手机'} description={d.createdAt?`配对于 ${new Date(d.createdAt*1000).toLocaleDateString('zh-CN')}`:'已授权访问此电脑'}><Button onClick={()=>setRevoke(d.id)} disabled={busy}>移除</Button></SettingRow>):<div className="empty-line">还没有配对设备。点击“添加设备”开始。</div>}</div></Section><ConnectionSettings data={data} busy={locked} action={action}/></>}
   {page==='teams'&&<TeamsPanel disabled={!loaded||recoveryLocked}/>}
   {page==='history'&&<HistoryPanel disabled={!loaded||recoveryLocked}/>}
   {page==='diagnosis'&&<><UpdatesPanel status={data.updates} runningVersion={data.installation?.helper?.runningVerified?data.installation.helper.version:undefined} installedVersion={data.installation?.installedVersion} busy={busy} onCheck={checkUpdates} onRestart={operationId=>void action(async()=>{await invoke('restart_update',{operationId});say('已安排重启更新，正在保存工作并核对后台')})} onAutomatic={setAutomatic}/>{loaded&&<UpgradeRecoveryPanel snapshot={data} now={now} busy={busy} onAction={recover} onRefresh={()=>void refresh()} onDiagnostics={()=>setPage('diagnosis')}/>}<Section title="助理准备"><div className="settings-list"><SettingRow icon={Computer} title={data.assistantReadiness?.runtimeReady?'运行时已就绪':'运行时等待准备'} description={assistantPreparationMessage(data.assistantReadiness)}><Button disabled={assistantLocked} onClick={repairAssistant}>重新准备助理</Button></SettingRow></div></Section><details className="diagnostic-disclosure"><summary>诊断详情 · 运行环境与安装记录</summary><RuntimeReadinessPanel readiness={data.runtimeReadiness} now={now}/><InstallationPanel showDiagnostics={false} status={data.installation} onRefresh={()=>void refresh()} onDiagnostics={exportLogs} busy={busy} blockMutations={recoveryLocked} upgradeHistorical={recovery.upgradeHistorical} action={action} onUpgrade={recovery.action==='request_upgrade'?recover:undefined}/><Section title="连接状态"><div className="diagnostic-list">{[{icon:ShieldCheck,title:'安装与状态',description:data.installation?.consistent===false?'请从 Windows 开始菜单重新打开连接助手':'安装文件与实际状态目录一致',ok:data.installation?.consistent!==false,state:data.installation?.consistent===false?'需要处理':'一致'},{icon:Monitor,title:'后台监督',description:'负责在助手异常退出后恢复运行',ok:diagnosticRuntimeStatus(data,'supervisor',now).good,state:diagnosticRuntimeStatus(data,'supervisor',now).label},{icon:Computer,title:'电脑助手',description:data.installation?.helper?.runningVerified?`运行进程已核验 · ${data.installation.helper.pid}`:'尚未取得有效的助手运行进程证据',ok:diagnosticRuntimeStatus(data,'helper',now).good,state:diagnosticRuntimeStatus(data,'helper',now).label},{icon:Wifi,title:'连接线路',description:data.relay.host||'局域网、Cloudflare 或自有中转的实际可用状态',ok:ready,state:online?'已连接':ready?'线路已就绪':'待连接'},{icon:Command,title:'Codex 运行时',description:'桌面与 CLI 保留各自的会话和权限',ok:data.processes.some(p=>p.state==='在线'),state:`${data.processes.filter(p=>p.state==='在线').length} 个在线`}].map((item,index)=><div className="diagnostic-item" key={item.title}><span className="step-number">0{index+1}</span><item.icon size={21}/><div><strong>{item.title}</strong><p>{item.description}</p></div><Status good={item.ok}>{item.state}</Status></div>)}</div></Section>{data.connection?.lastSuccessAt&&<p className="subtle">最近中转活动：{new Date(data.connection.lastSuccessAt*1000).toLocaleString('zh-CN')}</p>}{data.issues?.map(issue=><div className="notice error" key={issue.stage}><Info size={16}/><span>{issue.message}<small className="error-stage">{operationDetails(issue)}</small></span></div>)}<StartupFailurePanel failure={data.supervisor.startupFailure}/><BackgroundFailureDetails supervisor={data.supervisor}/>{!!data.operationFailures?.length&&<Section title="最近操作失败"><div className="diagnostic-list">{data.operationFailures.slice().reverse().map(entry=><div className="diagnostic-item" key={entry.operationId}><Info size={16}/><div><strong>{operationDetails(entry)}</strong><p>已保存操作边界；原因需结合此操作诊断核对。</p></div></div>)}</div></Section>}</details><div className="export-row"><div><h3>分享诊断信息</h3><p>仅包含运行状态，不包含聊天内容与密钥。</p></div><Button icon={ArrowDownToLine} onClick={exportLogs} disabled={busy||!loaded}>导出诊断</Button></div></>}
   {page==='settings'&&<><Section title="运行方式"><div className="settings-list">
     <SettingRow icon={Power} title="登录后自动运行" description={startupDescription(data.startupStatus,data.startup)}><StartupControl status={data.startupStatus} enabled={data.startup} disabled={locked} onCheck={checkStartup} onOpenSettings={data.platform==='macos'?loginSettings:undefined} onToggle={toggleStartup}/></SettingRow>
     <SettingRow icon={Monitor} title="关闭窗口后继续连接" description="界面隐藏到托盘，连接保持在后台运行"><span className="fixed"><Check size={16}/>已开启</span></SettingRow>
     {keepAwake?.supported&&<SettingRow icon={PlayCircle} title="任务运行时保持电脑唤醒" description={holding?'Codex 正在运行任务，电脑暂时不会自动睡眠。任务结束后恢复系统设置':'Codex 有任务在运行时不让电脑自动睡眠，任务结束后恢复系统设置。屏幕仍会按系统设置熄灭'}><button className={`switch ${keepAwake.enabled?'on':''}`} role="switch" aria-label="任务运行时保持电脑唤醒" aria-checked={keepAwake.enabled} disabled={locked} onClick={toggleAwake}><span/></button></SettingRow>}
    </div></Section>
    <Section title="外观"><div className="settings-list"><SettingRow icon={Sun} title="界面主题" description="选择适合当前环境的外观"><div className="theme-picker">{(['system','light','dark'] as const).map((v,i)=><button key={v} aria-pressed={theme===v} className={theme===v?'selected':''} onClick={()=>chooseTheme(v)}>{['自动','浅色','深色'][i]}</button>)}</div></SettingRow></div></Section>
    <Section title="远程访问"><div className="settings-list"><SettingRow icon={Unplug} title={data.desired?'暂停远程连接':'远程连接已暂停'} description="暂停后，直到你再次开启前，手机将无法连接"><Button disabled={busy||!loaded||(!data.desired&&recoveryLocked)} onClick={()=>data.desired?setStop(true):setWizard(true)}>{data.desired?'暂停连接':'开启连接'}</Button></SettingRow></div></Section>
    <Section title="快捷键"><dl className="shortcut-list">{[['Ctrl K','搜索并执行任何操作'],['Ctrl 1','概览'],['Ctrl 2','设备与连接'],['Ctrl 3','更新与修复'],['Ctrl 4','设置'],['Ctrl 5','小组'],['Ctrl 6','历史会话'],['Ctrl R','刷新状态'],['Esc','关闭弹窗或退出引导']].map(([combo,what])=><div key={combo}><dt><Keys combo={combo}/></dt><dd>{what}</dd></div>)}</dl></Section>
   </>}
   {page==='settings'&&<StorageManagementPanel disabled={locked}/>}
   </>}
  </main><footer><span><ShieldCheck size={14}/>会话由电脑上的 Codex 管理</span><span>Pocket <b>·</b> {data.version}</span></footer>
  </div>
  {busy&&<div className="working" role="status"><LoaderCircle className="spin" size={16}/>正在处理</div>}
  {palette&&!modalOpen&&<CommandPalette commands={commands} onClose={()=>setPalette(false)}/>}
  {pair&&<div className="overlay" onClick={()=>{pairGeneration.current++;setPair(null)}}><section ref={pairDialog} className="modal" role="dialog" aria-modal="true" aria-labelledby="pair-title" onClick={e=>e.stopPropagation()}><button className="close icon-button" aria-label="关闭配对窗口" onClick={()=>{pairGeneration.current++;setPair(null)}}><X size={21}/></button><span className="modal-symbol"><Smartphone size={27}/></span><h2 id="pair-title">{pairDone?'配对完成':'连接你的手机'}</h2><p>{pairDone?'手机已获授权。打开手机端连接，继续你的 Codex 对话。':'在手机端打开扫码配对，对准下方二维码。'}</p><div className={`qr-wrap${pairDone?' done':''}`}>{pairDone?<div className="pair-success"><CheckCheck size={52}/></div>:seconds>0?<QRCodeSVG value={pair.payload} size={238} level="M" marginSize={2}/>:<div className="pair-success"><RefreshCw size={40}/><span>配对码已过期</span></div>}</div>{pairDone?<Button primary onClick={()=>{setPair(null);setWizard(false);setPage('devices')}}>完成</Button>:<><div className="pair-left" aria-hidden="true"><i style={{transform:`scaleX(${Math.min(1,seconds/pairingSeconds)})`}}/></div><div className="countdown">{seconds>0?`${Math.floor(seconds/60)}:${String(seconds%60).padStart(2,'0')} 后失效`:'请生成新的配对码'}</div><Button icon={RefreshCw} disabled={busy} onClick={()=>void beginPair(pairMethod.current)}>刷新配对码</Button></>}<div className="modal-note"><ShieldCheck size={14}/>配对信息仅在此设备显示</div></section></div>}
  {(stop||revoke)&&<div className="overlay"><section ref={confirmDialog} className="modal confirmation" role="dialog" aria-modal="true" aria-labelledby="confirm-title"><span className="modal-symbol"><Unplug size={25}/></span><h2 id="confirm-title">{revoke?'移除这台设备？':'暂停远程连接？'}</h2><p>{revoke?`“${data.devices.find(device=>device.id===revoke)?.name||'这台设备'}”将无法继续访问电脑。需要时可以重新扫码配对。`:'手机将暂时无法连接，电脑上的 Codex 任务会继续运行。'}</p><div className="modal-actions"><Button onClick={()=>{setRevoke(null);setStop(false)}}>取消</Button><Button primary disabled={busy} onClick={()=>revoke?void action(async()=>{await invoke('revoke_device',{id:revoke});setRevoke(null)}):toggle(false)}>{revoke?'移除设备':'暂停连接'}</Button></div></section></div>}
 </div>
}
