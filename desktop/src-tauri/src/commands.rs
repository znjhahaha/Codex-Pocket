use pocket_desktop_runtime::{connection::{self,OperationError},launcher,pairing,process,storage,supervisor};
use serde_json::{json,Value};
use std::{path::{Path,PathBuf},process::Command,sync::{Arc,Mutex},time::{Duration,Instant}};
use tauri::State;

#[cfg(all(test,windows))]
#[path = "commands_live_probe.rs"]
mod live_probe;

#[derive(Clone)]
pub struct Context {
    pub state:PathBuf,pub bin:PathBuf,pub operation:Arc<Mutex<()>>,
    pub startup_cache:Arc<Mutex<StartupCache>>,
    pub action_failures:Arc<Mutex<Vec<Value>>>,
    pub control_start_request:Arc<Mutex<Option<Instant>>>,
    pub control_start_error:Arc<Mutex<Option<OperationError>>>,
    pub background_recovery:Arc<Mutex<crate::background_recovery::BackgroundRecovery>>,
    pub preparation_error:Arc<Mutex<Option<OperationError>>>,
    /// Whether the tray is holding the computer awake right now (see `power`).
    pub keeping_awake:Arc<std::sync::atomic::AtomicBool>,
}
#[derive(Default)]
pub struct StartupCache {
    enabled:Option<bool>,failure:Option<OperationError>,checked_at:Option<Instant>,in_flight:bool,
    requires_approval:bool,
}
impl Context {
    pub fn new(state:PathBuf,bin:PathBuf)->Self{Self{state,bin,operation:Arc::new(Mutex::new(())),startup_cache:Arc::new(Mutex::new(StartupCache::default())),action_failures:Arc::new(Mutex::new(Vec::new())),control_start_request:Arc::new(Mutex::new(None)),control_start_error:Arc::new(Mutex::new(None)),background_recovery:Arc::new(Mutex::new(Default::default())),preparation_error:Arc::new(Mutex::new(None)),keeping_awake:Arc::new(std::sync::atomic::AtomicBool::new(false))}}
}
pub(crate) fn fail(stage:&str,error:anyhow::Error)->OperationError{OperationError::from_error(stage,&error)}
pub(crate) fn join_error(_:impl std::fmt::Display)->OperationError{OperationError::new("desktop","unavailable",true)}

fn core_preflight(c:&Context)->Result<(),OperationError>{
    let root=storage::install_root().map_err(|e|fail("installation",e))?;
    let (bin,state)=launcher::resolve_release(&root).map_err(|e|fail("installation",e))?;
    if bin!=c.bin||state!=c.state{return Err(OperationError::new("installation","installation_changed",false))}
    for name in ["config.json","agent.lock","control.json","status.json","devices.json","desktop/desired.json","desktop/supervisor.json","pairing-qr.json"] {
        storage::unredirected(&state.join(name)).map_err(|e|fail("state_access",e))?;
    }
    for name in ["pocket-agent.exe","pocket-supervisor.exe"] {
        launcher::verified_exe(&bin,name).map_err(|e|fail("installation",e))?;
    }
    Ok(())
}
pub(crate) fn preflight(c:&Context)->Result<(),OperationError>{
    core_preflight(c)?;
    #[cfg(not(target_os = "macos"))]
    for name in ["windows-startup.ps1","windows-common.ps1"]{launcher::verified_exe(&c.bin,name).map_err(|e|fail("installation",e))?;}
    Ok(())
}
fn devices(c:&Context)->anyhow::Result<Vec<Value>>{
    let result=process::local_control(&c.state,"devices",json!({}))?;
    Ok(result["data"].as_array().unwrap_or(&vec![]).iter().map(|d|json!({"id":d["id"],"name":d["name"],"createdAt":d["createdAt"]})).collect())
}
fn startup(c:&Context,action:&str)->anyhow::Result<Value>{
    #[cfg(target_os = "macos")]
    {let _=c;return pocket_desktop_runtime::macos::login(action);}
    #[cfg(not(target_os = "macos"))]
    {
    launcher::verified_exe(&c.bin,"windows-common.ps1")?;
    let script=launcher::verified_exe(&c.bin,"windows-startup.ps1")?;
    let mut cmd=Command::new(storage::powershell());
    cmd.args(["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File"]).arg(script).args(["-Action",action]);
    Ok(serde_json::from_slice(&process::run_bounded(cmd,15)?)?)
    }
}
// Dashboard, tray and diagnostic export only read evidence. Expiry removes a
// claim of current state; it never schedules another PowerShell child.
fn startup_enabled(c:&Context)->Result<Option<bool>,OperationError>{startup_cached(c)}
fn startup_cached(c:&Context)->Result<Option<bool>,OperationError>{
    let cache=c.startup_cache.lock().map_err(|_|OperationError::new("startup","login_task_status_failed",true))?;
    if cache.in_flight||!cache.checked_at.is_some_and(|at|at.elapsed()<Duration::from_secs(60)){return Ok(None);}
    if let Some(error)=&cache.failure{Err(error.clone())}else{Ok(cache.enabled)}
}
fn startup_cache_status(c:&Context)->&'static str{
    match c.startup_cache.lock(){Ok(cache) if cache.in_flight=>"pending",
        Ok(cache) if cache.checked_at.is_some_and(|at|at.elapsed()<Duration::from_secs(60))&&cache.enabled==Some(false)&&cache.failure.is_none()&&cache.requires_approval=>"requires_approval",
        Ok(cache) if cache.checked_at.is_some_and(|at|at.elapsed()<Duration::from_secs(60))&&cache.enabled.is_some()&&cache.failure.is_none()=>"known",_=>"unknown"}
}
pub(crate) fn invalidate_startup(c:&Context){
    if let Ok(mut cache)=c.startup_cache.lock(){cache.enabled=None;cache.failure=None;cache.checked_at=None;cache.requires_approval=false;}
}
fn check_startup_with(c:&Context,query:impl FnOnce()->Result<bool,OperationError>)->Result<bool,OperationError>{
    {
        let mut cache=c.startup_cache.lock().map_err(|_|OperationError::new("startup","login_task_status_failed",true))?;
        if cache.in_flight{return Err(OperationError::new("startup","operation_busy",true));}
        cache.in_flight=true;cache.enabled=None;cache.failure=None;cache.checked_at=None;cache.requires_approval=false;
    }
    let result=query();
    let mut cache=c.startup_cache.lock().map_err(|_|OperationError::new("startup","login_task_status_failed",true))?;
    cache.in_flight=false;cache.checked_at=Some(Instant::now());
    match &result{Ok(value)=>cache.enabled=Some(*value),Err(error)=>cache.failure=Some(error.clone())}
    result
}
fn startup_readback(value:&Value)->anyhow::Result<bool>{
    let enabled=value["enabled"].as_bool().ok_or_else(||anyhow::anyhow!("Invalid startup status"))?;
    let registered=value["registered"].as_bool().ok_or_else(||anyhow::anyhow!("Invalid startup registration"))?;
    anyhow::ensure!(!enabled||registered,"Unregistered startup cannot be enabled");Ok(enabled)
}
fn startup_observe(c:&Context,value:&Value)->anyhow::Result<bool>{
    let enabled=startup_readback(value)?;
    let approval=match value.get("requiresApproval") {
        None=>false,
        Some(value)=>value.as_bool().ok_or_else(||anyhow::anyhow!("Invalid startup approval status"))?,
    };
    anyhow::ensure!(!approval || (!enabled && value["registered"]==true),"Invalid startup approval state");
    c.startup_cache.lock().map_err(|_|anyhow::anyhow!("Startup cache unavailable"))?.requires_approval=approval;
    Ok(enabled)
}
fn connectivity_status(c:&Context)->Value {
    pocket_desktop_runtime::connectivity::ConnectivityManager::new(storage::control(&c.state).join("connectivity"),c.bin.clone()).map(|m|json!(m.status())).unwrap_or(Value::Null)
}
fn public_upgrade(value:&Value)->Value {
    if !value.is_object(){return Value::Null}
    json!({"schema":value["schema"],"operationId":value["operationId"],
        "fromGeneration":value["fromGeneration"],"toGeneration":value["toGeneration"],
        "phase":value["phase"],"updatedAt":value["updatedAt"],"failure":value["failure"],
        "bridgeRestartRequired":value["bridgeRestartRequired"].as_bool()})
}
fn public_startup_failure(value:&Value)->Value{
    let valid_pair=matches!((value["phase"].as_str(),value["code"].as_str()),
        (Some("state_path"),Some("state_path_invalid"))|(Some("state_access"),Some("state_access_failed"))|
        (Some("state_lock"),Some("state_lock_failed"|"state_lock_contended"))|(Some("config"),Some("config_load_failed"))|
        (Some("identity"),Some("identity_load_failed"))|(Some("broker"),Some("broker_open_failed"))|(Some("control_bind"),Some("control_bind_failed"))|
        (Some("handoff"),Some("handoff_recovery_failed"))|(Some("assistant_restore"),Some("assistant_restore_failed")));
    let id=value["operationId"].as_str().filter(|s|s.len()==36&&s.bytes().enumerate().all(|(i,b)|if [8,13,18,23].contains(&i){b==b'-'}else{b.is_ascii_digit()||(b'a'..=b'f').contains(&b)}));
    if value["schema"]!=1||!valid_pair||id.is_none()||!value["pid"].as_u64().is_some_and(|pid|pid>0&&pid<=u32::MAX as u64)||!value["time"].as_u64().is_some_and(|time|time>0){return Value::Null;}
    let generation=value["runtimeGeneration"].as_str().filter(|s|s.len()==64&&s.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b)));
    json!({"schema":1,"operationId":id,"pid":value["pid"],"runtimeGeneration":generation,"time":value["time"],"phase":value["phase"],"code":value["code"],
        "osCode":value["osCode"].as_i64().filter(|n|i32::try_from(*n).is_ok())})
}
fn public_launch_failure(value:&Value)->Value{
    use supervisor::startup_failure::{LaunchFailure,LaunchFailureCode};
    let Ok(failure)=serde_json::from_value::<LaunchFailure>(value.clone()) else{return Value::Null;};
    let expected=match failure.code {LaunchFailureCode::TrayVerificationFailed=>"tray_verify",LaunchFailureCode::TraySpawnFailed=>"tray_spawn",LaunchFailureCode::HelperSpawnFailed=>"helper_spawn"};
    if failure.schema!=1||failure.phase!=expected||failure.supervisor_pid==0||failure.time==0
        ||!supervisor::upgrade::local::canonical_uuid(&failure.operation_id)
        ||failure.runtime_generation.as_ref().is_some_and(|g|g.len()!=64||!g.bytes().all(|b|b.is_ascii_digit()||(b'a'..=b'f').contains(&b))){return Value::Null;}
    json!(failure)
}
fn read_required_config(state:&Path)->Result<Value,OperationError>{
    let value=storage::read::<Value>(&state.join("config.json"));
    match value {
        Ok(value) if value.is_object()=>Ok(value),
        result=>{
            let (code,os)=match result {
                Ok(_)=>("state_config_invalid",None),
                Err(error)=>{
                    let io=error.downcast_ref::<std::io::Error>();
                    let code=if error.downcast_ref::<storage::RedirectedPath>().is_some(){"path_redirected"}
                    else if io.is_some_and(|e|e.kind()==std::io::ErrorKind::NotFound){"state_config_missing"}
                    else if io.is_some_and(|e|e.kind()==std::io::ErrorKind::PermissionDenied){"state_config_permission_denied"}
                    else if error.downcast_ref::<serde_json::Error>().is_some(){"state_config_invalid"}
                    else{"state_config_io_failed"};
                    (code,io.and_then(|e|e.raw_os_error()))
                }
            };
            let mut error=OperationError::new("state_read",code,false);error.os_code=os;
            error.message=match code {
                "state_config_missing" if cfg!(target_os="macos")=>"未找到必需的本机配置。请从应用程序重新打开 Pocket 并查看安装诊断。",
                "state_config_missing"=>"未找到必需的本机配置。请从开始菜单重新打开 Pocket 并查看安装诊断。",
                "state_config_invalid"=>"必需的本机配置格式无效。请查看安装诊断；现有配置未被覆盖。",
                "state_config_permission_denied" if cfg!(target_os="macos")=>"当前用户无法读取必需的本机配置。请检查安装与当前 macOS 用户。",
                "state_config_permission_denied"=>"当前用户无法读取必需的本机配置。请检查安装与当前 Windows 用户。",
                _=>"无法读取必需的本机配置。请查看安装诊断；尚未进入线路连接阶段。",
            }.into();Err(error)
        }
    }
}
fn optional_state<T:serde::de::DeserializeOwned>(path:&Path)->anyhow::Result<Option<T>>{
    match storage::read(path){Ok(value)=>Ok(Some(value)),Err(error) if error.downcast_ref::<std::io::Error>().is_some_and(|e|e.kind()==std::io::ErrorKind::NotFound)=>Ok(None),Err(error)=>Err(error)}
}
#[derive(serde::Serialize,serde::Deserialize,Default,Clone,Copy)]
struct KeepAwake{enabled:bool}
fn keep_awake_path(state:&Path)->PathBuf{storage::control(state).join("keep-awake.json")}
/// Off until someone turns it on: a computer that stops sleeping by itself would be a surprise.
fn keep_awake_enabled(state:&Path)->bool{optional_state::<KeepAwake>(&keep_awake_path(state)).ok().flatten().unwrap_or_default().enabled}
/// What Codex is doing, from the helper's own verified count. Null fields mean the helper could not verify it.
fn activity(status:&Value,authoritative:bool,now:u64)->Value{
    let live=&status["lifecycle"];
    if !authoritative||!live["observedAt"].as_u64().is_some_and(|at|connection::fresh(at,now)){return Value::Null}
    // `observedTurns` is what the runtimes that answered were seen doing: a lower bound when not all could be verified.
    json!({"observedAt":live["observedAt"],"activeTurns":live["activeTurns"],"observedTurns":live["observedActiveTurns"],"pendingQuestions":live["pendingQuestions"]})
}
fn snapshot(c:&Context)->Value{
    let current=current_context(c);let c=&current;
    let mut issues=Vec::<OperationError>::new();
    if let Ok(error)=c.preparation_error.lock(){if let Some(error)=error.as_ref(){issues.push(error.clone());}}
    let consistent=match preflight(c){Ok(())=>true,Err(e)=>{issues.push(e);false}};
    let mut config=Value::Null;let mut status=Value::Null;let mut supervisor=json!(supervisor::Status::default());
    let mut desired=storage::Desired::default();let mut paired=Vec::new();let mut startup_on=None;
    if consistent {
        match read_required_config(&c.state){Ok(v)=>config=v,Err(e)=>issues.push(e)}
        match optional_state::<storage::Desired>(&storage::control(&c.state).join("desired.json")){Ok(Some(v))=>desired=v,Ok(None)=>{},Err(e)=>issues.push(fail("desired_read",e))}
        match optional_state::<supervisor::Status>(&storage::control(&c.state).join("supervisor.json")){Ok(Some(v))=>supervisor=json!(v),Ok(None)=>{},Err(e)=>issues.push(fail("supervisor_read",e))}
        if config.is_object(){
        match process::local_control(&c.state,"status",json!({})){Ok(v)=>status=v,Err(e)=>issues.push(fail("helper_control",e))}
        match devices(c){Ok(v)=>paired=v,Err(e)=>issues.push(fail("devices",e))}
        match startup_enabled(c){Ok(v)=>startup_on=v,Err(e)=>issues.push(e)}
        }
    }
    let mut routes=if status.is_object(){json!({"routes":status["routes"],"routeStatus":status["routeStatus"],"routePreferences":status["routePreferences"],"policy":status["policy"]})}else{Value::Null};
    if status.is_object(){if let Ok(catalog)=process::local_control(&c.state,"routes/read",json!({})){routes["routePreferences"]=catalog["routePreferences"].clone();}}
    let installed_generation=pocket_desktop_runtime::installation::generation(&c.bin).unwrap_or_default();
    let installed_version=storage::read::<Value>(&c.bin.join(pocket_desktop_runtime::platform::MANIFEST)).ok().and_then(|v|v["version"].as_str().map(str::to_owned)).unwrap_or_default();
    let mut installation=pocket_desktop_runtime::installation::report(&installed_generation,&installed_version,
        &pocket_desktop_runtime::installation::RuntimeStamp::current(),&supervisor["runtime"],&status["helperRuntime"],consistent);
    // A former launch failure is historical once the installed helper is actually
    // verified and answering fresh authenticated control. Spawn success alone
    // must not dismiss it. The persisted operation history remains available.
    project_control_start_error(c,consistent&&installation["helper"]["runningVerified"]==true&&installation["helper"]["state"]=="current"
        &&connection::fresh(status["updatedAt"].as_u64().unwrap_or(0),storage::now()),&mut issues);
    #[cfg(not(target_os = "macos"))]
    { installation["optionalIntegrations"]=match storage::local_app_data() {
        Ok(root)=>crate::installed_integrations::read_status(&root.join("CodexPocket"),&c.bin,&c.state,consistent),
        Err(_)=>crate::installed_integrations::public_status(&Value::Null),
    };
    if consistent&&installation["optionalIntegrations"]["recordState"]=="available" {
        // Hash validation permits an explicit attempt; it is not proof that the
        // installer protocol or Task Scheduler is available on this machine.
        installation["optionalIntegrations"]["repairCheckAvailable"]=json!(crate::installed_integrations::repair_check_available(&c.bin,&installed_generation));
    }
    }
    #[cfg(target_os = "macos")]
    { installation["optionalIntegrations"]=Value::Null; }
    if consistent {
        match supervisor::upgrade::read_status(&c.state) {
            Ok(value)=>installation["upgrade"]=public_upgrade(&json!(value)),
            Err(e)=>issues.push(fail("upgrade_read",e)),
        }
    }
    supervisor["upgrade"]=public_upgrade(&supervisor["upgrade"]);
    supervisor["startupFailure"]=public_startup_failure(&supervisor["startupFailure"]);
    supervisor["trayStartupFailure"]=public_launch_failure(&supervisor["trayStartupFailure"]);
    supervisor["helperSpawnFailure"]=public_launch_failure(&supervisor["helperSpawnFailure"]);
    let connectivity=if consistent {connectivity_status(c)}else{Value::Null};
    // Route catalog and readiness must come from the same response: a network
    // refresh can change a same-ID endpoint between status and routes/read.
    let readiness=connection::route_readiness(&routes,&connectivity,storage::now());
    if status.is_object(){
        status["usableRoutes"]=json!(readiness.ready_ids.len());
        if routes["routes"].is_array(){status["routes"]=routes["routes"].clone();}
    }
    let authoritative=consistent&&status["protocol"]==1&&status["computerId"]==config["computerId"]&&installation["helper"]["runningVerified"]==true
        &&installation["supervisor"]["runningVerified"]==true&&supervisor["childPid"]==status["helperRuntime"]["pid"]
        &&connection::fresh(supervisor["updatedAt"].as_u64().unwrap_or(0),storage::now())&&connection::fresh(status["updatedAt"].as_u64().unwrap_or(0),storage::now());
    let mut runtime_readiness=pocket_desktop_runtime::diagnostics::readiness(&status,storage::now());
    if !authoritative{runtime_readiness["authoritative"]=json!(false);runtime_readiness["ready"]=json!(false);}
    runtime_readiness["localDesktop"] = json!(pocket_desktop_runtime::desktop_presence::observe());
    if consistent && installation["ui"]["runningVerified"] == true
        && std::env::current_exe().ok().is_some_and(|exe|
            pocket_desktop_runtime::local_update::is_staged_dashboard(&c.state, &exe, &c.bin)) {
        installation["ui"]["state"] = json!("staged_dashboard");
        installation["restartRequired"] = json!(["helper", "supervisor"].iter()
            .any(|role| installation[*role]["state"] == "restart_required"));
    }
    #[cfg(not(target_os = "macos"))]
    let mut updates = if consistent { pocket_desktop_runtime::updates::public_status(&c.state) } else { Value::Null };
    #[cfg(target_os = "macos")]
    let mut updates = if consistent { pocket_desktop_runtime::macos::public_status(&c.state) } else { Value::Null };
    #[cfg(target_os = "macos")]
    if updates.is_object(){let(available,automatic)=crate::macos::status();updates["automatic"]=json!(automatic);if !available{updates["phase"]=json!("unavailable");}}
    if authoritative && updates["phase"] == "waiting_idle" {
        updates["waitReason"] = json!(pocket_desktop_runtime::diagnostics::update_wait_reason(&status, storage::now()));
    }
    let assistant=if authoritative{process::local_control(&c.state,"assistant/status",json!({})).unwrap_or(Value::Null)}else{Value::Null};
    let available=authoritative&&desired.enabled&&supervisor["phase"]=="running"&&!readiness.ready_ids.is_empty();
    let phase=connection::phase(&desired,consistent,&supervisor,&status,storage::now());
    let processes:Vec<_>=status["runtimes"].as_array().unwrap_or(&vec![]).iter().map(|r|json!({"name":r["source"].as_str().unwrap_or("Codex"),"role":r["role"]["kind"],"agentName":r["agentName"],"state":if authoritative&&r["online"]==true{"在线"}else{"未核验"},"version":r["version"],"bridgeVersion":r["bridgeVersion"],"helperVersion":r["helperVersion"],"bridgeUpdatePending":r["bridgeUpdatePending"]})).collect();
    let relay=config["relayUrl"].as_str().or(config["relay_url"].as_str()).unwrap_or("");
    let host=relay.split("://").nth(1).unwrap_or("").split('/').next().unwrap_or("").split('@').next_back().unwrap_or("").split('?').next().unwrap_or("");
    json!({"platform":std::env::consts::OS,"computerName":config["computerName"].as_str().or(config["computer_name"].as_str()).unwrap_or("此电脑"),"desired":desired.enabled,"supervisor":supervisor,"startupStatus":if consistent{startup_cache_status(c)}else{"unknown"},
        "relay":{"state":status["state"].as_str().unwrap_or("unknown"),"host":host},"devices":paired,"processes":processes,"version":env!("CARGO_PKG_VERSION"),"startup":startup_on,
        "runtimeReadiness":runtime_readiness,"assistantReadiness":assistant,"updates":updates,
        "activity":activity(&status,authoritative,storage::now()),
        "keepAwake":{"supported":crate::power::SUPPORTED,"enabled":consistent&&keep_awake_enabled(&c.state),"holding":c.keeping_awake.load(std::sync::atomic::Ordering::Relaxed)},
        "backgroundRecovery":c.background_recovery.lock().ok().map(|v|json!(*v)),
        "installation":installation,"connection":{"phase":phase,"connected":phase=="connected","available":available,"configuredRoutes":readiness.configured,"usableRoutes":if available{readiness.ready_ids.len()}else{0},"readyRouteIds":if available{readiness.ready_ids}else{Vec::new()},"authenticatedPhone":status["authenticatedPhone"],"helperUpdatedAt":status["updatedAt"].as_u64().unwrap_or(0),"lastSuccessAt":status["lastActivityAt"],"desiredChangedAt":desired.changed_at},
        "issues":issues,"operationFailures":crate::operation_failures::history(c),"discoveryErrors":status["discoveryErrors"],"routes":routes,"cloudflareReceipt":if consistent {storage::read::<Value>(&storage::control(&c.state).join("connectivity/fixed-tunnel.json")).unwrap_or(Value::Null)}else{Value::Null},"connectivity":connectivity,"helperVersion":status["helperVersion"],"sessionPreferences":if consistent&&desired.enabled {process::local_control(&c.state,"session/preferences/read",json!({})).unwrap_or(Value::Null)}else{Value::Null}})
}
/// What the tray shows and does on one turn of its loop.
pub struct TrayState{pub tooltip:String,pub remote_enabled:bool,pub keep_awake:bool}
pub fn tray_state(c:&Context)->TrayState{
    // Read-only probes may wait for a missing helper. Do not hold the action
    // mutex during them: manual recovery must remain reachable. Re-read mutable
    // intent under the mutex before dispatch; live duplicate ownership is also
    // rejected by the supervisor's user/state locks.
    let mut report=snapshot(c);
    if let Ok(_guard)=c.operation.try_lock(){
        if let (Ok(desired),Ok(upgrade))=(storage::read::<storage::Desired>(&storage::control(&c.state).join("desired.json")),supervisor::upgrade::read_status(&c.state)){
            report["desired"]=json!(desired.enabled);
            report["installation"]["upgrade"]=public_upgrade(&json!(upgrade));
            advance_background_recovery(c,&report,storage::now(),||start_local_control(c,true));
        }
    }
    let label=match report["connection"]["phase"].as_str(){Some("connected")=>"连接线路已就绪",Some("ready")=>"可以扫码配对",Some("setup_required")=>"请选择连接方式",Some("stopped")=>"远程连接已暂停",Some("failed")=>"连接需要检查",Some("starting")=>"正在启动助手",_=>"正在准备连接"};
    // The remaining control probes may have outlived the reading that started this pass.
    if !connection::fresh(report["activity"]["observedAt"].as_u64().unwrap_or(0),storage::now()){
        report["activity"]=Value::Null;
    }
    TrayState{tooltip:tray_tooltip(label,&report["activity"]),remote_enabled:report["desired"]==true,
        keep_awake:crate::power::wanted(report["keepAwake"]["enabled"]==true,&report["activity"])}
}
fn tray_tooltip(label:&str,activity:&Value)->String{
    match crate::power::running(activity){
        0=>format!("Codex Pocket · {label}"),
        turns=>format!("Codex Pocket · {label} · {turns} 个任务运行中"),
    }
}
#[tauri::command]
pub async fn set_keep_awake(context:State<'_,Context>,enabled:bool)->Result<(),OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;
        core_preflight(&c)?;
        storage::private_dir(&storage::control(&c.state)).map_err(|e|fail("state_access",e))?;
        storage::atomic(&keep_awake_path(&c.state),&KeepAwake{enabled}).map_err(|e|fail("state_access",e))
    }).await.map_err(join_error)?
}
/// Show an exported diagnostics file in its folder. Only a file this application wrote there is shown.
#[tauri::command]
pub async fn reveal_diagnostics(path:String)->Result<(),OperationError>{
    tauri::async_runtime::spawn_blocking(move||{
        let root=storage::diagnostics_root().map_err(|e|fail("export",e))?;
        let file=exported_diagnostics(&root,Path::new(&path)).ok_or_else(||OperationError::new("export","diagnostics_path_rejected",false))?;
        #[cfg(windows)]
        {let mut select=std::ffi::OsString::from("/select,");select.push(&file);Command::new("explorer.exe").arg(select).spawn().map_err(|e|fail("export",e.into()))?;}
        #[cfg(target_os = "macos")]
        Command::new("/usr/bin/open").arg("-R").arg(&file).spawn().map_err(|e|fail("export",e.into()))?;
        #[cfg(not(any(windows,target_os = "macos")))]
        let _=file;
        Ok(())
    }).await.map_err(join_error)?
}
/// The file itself when it is a diagnostics export directly inside the diagnostics folder, else nothing.
fn exported_diagnostics(root:&Path,path:&Path)->Option<PathBuf>{
    let name=path.file_name()?.to_str()?;
    let stamp=name.strip_prefix("diagnostics-")?.strip_suffix(".json")?;
    if stamp.is_empty()||!stamp.bytes().all(|b|b.is_ascii_digit())||path.parent()?!=root{return None}
    let file=root.join(name);
    file.is_file().then_some(file)
}
#[tauri::command]
pub async fn dashboard(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||snapshot(&c)).await.map_err(join_error)
}
#[tauri::command]
pub async fn check_updates(context:State<'_,Context>,app:tauri::AppHandle)->Result<Value,OperationError>{
    #[cfg(target_os = "macos")]
    {
        let c=context.inner().clone();
        macos_update_action(app,None).await?;
        return Ok(pocket_desktop_runtime::macos::public_status(&c.state));
    }
    #[cfg(not(target_os = "macos"))]
    {let _=app;
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
        core_preflight(&c)?;let root=storage::install_root().map_err(|e|fail("updates",e))?;
        pocket_desktop_runtime::updates::check_and_stage(&root,&c.state).map_err(|e|fail("updates",e))?;
        #[cfg(windows)]
        {
            pocket_desktop_runtime::manager_update::retry(&c.state).map_err(|e|fail("updates",e))?;
            pocket_desktop_runtime::manager_update::reconcile(&root,&c.state).map_err(|e|fail("updates",e))?;
        }
        Ok(pocket_desktop_runtime::updates::public_status(&c.state))
    }).await.map_err(join_error)?
    }
}
#[tauri::command]
pub async fn restart_update(context:State<'_,Context>,operation_id:String)->Result<Value,OperationError>{
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("updates","operation_busy",true))?;
        let current=current_context(&c);core_preflight(&current)?;
        let root=storage::install_root().map_err(|e|fail("updates",e))?;
        pocket_desktop_runtime::local_update::request_restart(&root,&c.state,&operation_id).map_err(|e|fail("updates",e))?;
        Ok(pocket_desktop_runtime::updates::public_status(&c.state))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn acknowledge_restart_notice(context:State<'_,Context>,operation_id:String,notice_id:String)->Result<(),OperationError>{
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("updates","operation_busy",true))?;
        let current=current_context(&c);core_preflight(&current)?;
        pocket_desktop_runtime::local_update::acknowledge_restart_notice(&c.state,&operation_id,&notice_id).map_err(|e|fail("updates",e))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn set_automatic_updates(context:State<'_,Context>,enabled:bool,app:tauri::AppHandle)->Result<(),OperationError>{
    #[cfg(target_os = "macos")]
    {let _=context;return macos_update_action(app,Some(enabled)).await;}
    #[cfg(not(target_os = "macos"))]
    {let _=app;
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
        core_preflight(&c)?;pocket_desktop_runtime::updates::set_automatic(&c.state,enabled).map_err(|e|fail("updates",e))
    }).await.map_err(join_error)?
    }
}
#[cfg(target_os = "macos")]
async fn macos_update_action(app:tauri::AppHandle,automatic:Option<bool>)->Result<(),OperationError>{
    let(tx,rx)=std::sync::mpsc::sync_channel(1);
    app.run_on_main_thread(move||{let ok=match automatic{Some(enabled)=>crate::macos::automatic_updates(enabled),None=>crate::macos::check_updates()};let _=tx.send(ok);}).map_err(join_error)?;
    let ok=tauri::async_runtime::spawn_blocking(move||rx.recv_timeout(Duration::from_secs(5))).await.map_err(join_error)?.map_err(join_error)?;
    if !ok{return Err(OperationError::new("updates","macos_updater_unavailable",false))}Ok(())
}
#[tauri::command]
pub async fn repair_assistant(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("assistant","operation_busy",true))?;
        core_preflight(&c)?;
        process::local_control(&c.state,"assistant/prepare",json!({"commandId":format!("desktop-prepare-{}",storage::now())})).map_err(|e|fail("assistant",e))
    }).await.map_err(join_error)?
}
fn current_context(c:&Context)->Context {
    let mut current=c.clone();
    if let Ok(root)=storage::install_root(){if let Ok((bin,state))=launcher::resolve_release(&root){
        if state==c.state{current.bin=bin;}
    }}
    current
}
#[tauri::command]
pub async fn request_upgrade(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("upgrade","operation_busy",true))?;
        preflight(&c)?;
        if let Some(existing)=supervisor::upgrade::read_status(&c.state).map_err(|e|fail("upgrade_read",e))? {
            // Repeated clicks inspect/resume the existing operation instead of replacing it.
            if !existing.phase.terminal() {
                return supervisor::upgrade::resume_upgrade(&existing.install_root,&c.state).map(|s|public_upgrade(&json!(s))).map_err(|e|fail("upgrade",e));
            }
            if existing.phase==supervisor::upgrade::Phase::WaitingRestart &&
                pocket_desktop_runtime::installation::generation(&c.bin).ok().as_deref()==Some(&existing.to_generation) {
                return Ok(public_upgrade(&json!(existing)));
            }
        }
        let report=snapshot(&c);
        let source=&report["installation"]["supervisor"];
        if source["runningVerified"]!=true || source["state"]!="restart_required" {
            return Err(OperationError::new("upgrade","upgrade_unverified",false));
        }
        let from=source["generation"].as_str().ok_or_else(||OperationError::new("upgrade","upgrade_unverified",false))?;
        let root=storage::install_root().map_err(|e|fail("installation",e))?;
        supervisor::upgrade::request_upgrade(&root,&c.state,from).map(|s|public_upgrade(&json!(s))).map_err(|e|fail("upgrade",e))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn set_remote(context:State<'_,Context>,enabled:bool)->Result<(),OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let result=(||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;
        core_preflight(&c)?;
        set_remote_desired(&c.state,enabled,|_|manual_control_attempt(&c,||start_local_control(&c,true)))
        })();crate::operation_failures::record_result(&c,result)
    }).await.map_err(join_error)?
}
fn set_remote_desired(state:&Path,enabled:bool,mut startup:impl FnMut(&str)->anyhow::Result<Value>)->Result<(),OperationError>{
    // Pausing only needs the validated state file, even if Task Scheduler is unavailable.
    if !enabled {return storage::set_desired(state,false).map_err(|e|fail("state_access",e));}
    let previous=optional_state::<storage::Desired>(&storage::control(state).join("desired.json")).map_err(|e|fail("desired_read",e))?.unwrap_or_default();
    if !previous.enabled{storage::set_desired(state,true).map_err(|e|fail("state_access",e))?;}
    if let Err(error)=startup("Start") {
        if !previous.enabled{storage::atomic(&storage::control(state).join("desired.json"),&previous).map_err(|e|fail("state_access",e))?;}
        return Err(control_start_failure(error));
    }
    Ok(())
}
fn start_control_with(c:&Context,explicit_retry:bool,launch:impl FnOnce()->anyhow::Result<()>)->anyhow::Result<Value>{
    let mut pending=c.control_start_request.lock().map_err(|_|anyhow::anyhow!("Start request unavailable"))?;
    if explicit_retry{*pending=None;}
    if pending.is_some_and(|at|at.elapsed()<Duration::from_secs(30)){
        return Ok(json!({"requested":false,"state":"request_pending","runtimeVerification":"pending"}));
    }
    launch()?;*pending=Some(Instant::now());
    Ok(json!({"requested":true,"state":"start_requested","runtimeVerification":"pending"}))
}
fn start_local_control(c:&Context,explicit_retry:bool)->anyhow::Result<Value>{
    // Manual control uses only the current installed core. Optional scripts and
    // Task Scheduler do not gate this path, and desired.json is untouched here.
    let root=storage::install_root()?;
    let (bin,state)=launcher::resolve_release(&root)?;
    anyhow::ensure!(bin==c.bin&&state==c.state,"Installation changed");
    start_control_with(c,explicit_retry,||launcher::start_supervisor(&bin,&state))
}
fn advance_background_recovery(c:&Context,report:&Value,now:u64,launch:impl FnOnce()->anyhow::Result<Value>){
    let Ok(mut recovery)=c.background_recovery.lock() else{return;};
    if !recovery.observe(report,now){return;}
    let result=launch().map_err(control_start_failure);
    if result.is_err(){recovery.spawn_failed();}
    if let Ok(mut error)=c.control_start_error.lock(){*error=result.as_ref().err().cloned();}
    let _=crate::operation_failures::record_result(c,result);
}
fn manual_control_attempt(c:&Context,launch:impl FnOnce()->anyhow::Result<Value>)->anyhow::Result<Value>{
    let result=launch();
    if let Ok(mut recovery)=c.background_recovery.lock(){recovery.manual_attempt(storage::now(),result.is_ok());}
    result
}
pub fn manual_open(c:&Context){
    let Ok(_guard)=c.operation.try_lock() else{return;};
    let result=manual_control_attempt(c,||start_local_control(c,false)).map_err(control_start_failure);
    if let Ok(mut error)=c.control_start_error.lock(){*error=result.as_ref().err().cloned();}
    let _=crate::operation_failures::record_result(c,result);
}
fn project_control_start_error(c:&Context,helper_verified:bool,issues:&mut Vec<OperationError>){
    if let Ok(mut error)=c.control_start_error.lock(){
        if helper_verified {*error=None;}
        else if let Some(value)=error.as_ref(){issues.push(value.clone());}
    }
}
fn control_start_failure(error:anyhow::Error)->OperationError{
    let mut error=fail("startup",error);
    if error.code=="startup_failed"{
        error.code="control_start_failed".into();
        error.message="本机控制服务启动请求失败。请查看安装与状态诊断；尚未确认后台就绪。".into();
    }
    error
}
#[tauri::command]
pub async fn pair_device(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;
        preflight(&c)?;
        let status=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"status",&[]).map_err(|e|fail("helper_control",e))?;
        let desired=storage::read::<storage::Desired>(&storage::control(&c.state).join("desired.json")).map_err(|e|fail("state_access",e))?;
        let supervisor=storage::read::<Value>(&storage::control(&c.state).join("supervisor.json")).map_err(|e|fail("supervisor",e))?;
        connection::ensure_pairable(&desired,&supervisor,&status,&connectivity_status(&c),storage::now())?;
        let baseline=devices(&c).map_err(|e|fail("devices",e))?.iter().map(|v|v["id"].clone()).collect::<Vec<_>>();
        let result=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"pair",&[]).map_err(|e|fail("pairing",e))?;
        let payload=pairing::read_payload(&c.state,&result,storage::now()).map_err(|e|fail("pairing_payload",e))?;
        Ok(json!({"payload":payload.to_string(),"expiresAt":result["expiresAt"],"baselineIds":baseline}))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn revoke_device(context:State<'_,Context>,id:String)->Result<(),OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if id.len()>128||id.is_empty()||!id.bytes().all(|b|b.is_ascii_alphanumeric()||b==b'-'||b==b'_'){return Err(OperationError::new("devices","invalid_device",false))}
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;preflight(&c)?;
        process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"revoke",&["--device-id",&id]).map_err(|e|fail("devices",e))?;Ok(())
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn check_startup(context:State<'_,Context>)->Result<bool,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("startup","operation_busy",true))?;
        preflight(&c)?;
        check_startup_with(&c,||startup(&c,"Status").and_then(|v|startup_observe(&c,&v)).map_err(|e|{
            let mut error=fail("startup",e);error.code="login_task_status_failed".into();
            error.message="登录任务状态暂时无法读取。手动连接可以继续；请在偏好设置中重试核验登录任务。".into();error
        }))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn set_startup(context:State<'_,Context>,enabled:bool)->Result<(),OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;preflight(&c)?;
        check_startup_with(&c,||{
            startup(&c,if enabled{"Enable"}else{"Disable"}).and_then(|v|{
                let actual=startup_observe(&c,&v)?;
                anyhow::ensure!(actual==enabled || (enabled && v["requiresApproval"]==true),"Startup readback differs from requested state");Ok(actual)
            }).map_err(|e|fail("startup",e))
        })?;Ok(())
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn open_login_settings()->Result<(),OperationError>{
    #[cfg(target_os="macos")]
    return tauri::async_runtime::spawn_blocking(||{
        pocket_desktop_runtime::macos::login("OpenSettings").map(|_|()).map_err(|e|fail("startup",e))
    }).await.map_err(join_error)?;
    #[cfg(not(target_os="macos"))]
    Err(OperationError::new("startup","unsupported_platform",false))
}
#[tauri::command]
pub async fn assistant_storage_read(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        preflight(&c)?;
        process::local_control(&c.state,"assistant/storage/read",json!({})).map_err(|e|fail("assistant_storage",e))
    }).await.map_err(join_error)?
}

/// The conversations with a team in them and the teams kept to be used again. A team is begun and spoken to
/// from a phone: this window reads them, stops a member and keeps the parts, and has no way to say anything to one.
#[tauri::command]
pub async fn teams(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        preflight(&c)?;
        process::local_control(&c.state,"team/list",json!({})).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
fn team_id(id:&str)->bool{!id.is_empty()&&id.len()<=64&&id.bytes().all(|b|b.is_ascii_alphanumeric()||b==b'-')}
#[tauri::command]
pub async fn team_stop(context:State<'_,Context>,room_id:String,member:Option<String>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||member.as_deref().is_some_and(|name|!team_name(name)){
            return Err(OperationError::new("teams","invalid_params",false));
        }
        preflight(&c)?;
        let mut params=json!({"roomId":room_id});
        if let Some(name)=member{params["member"]=json!(name);}
        process::local_control(&c.state,"team/stop",params).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
fn team_name(name:&str)->bool{!name.is_empty()&&name.chars().count()<=24&&!name.chars().any(char::is_control)}
/// What names one thing kept in a room (something that waits for a member, an ask that was not started).
fn team_ref(id:&str)->bool{!id.is_empty()&&id.len()<=64&&id.bytes().all(|b|b.is_ascii_alphanumeric()||b"-_.:".contains(&b))}
/// A room's rules as the helper takes them: three switches and how deep work is passed on, and nothing else.
fn team_rules(rules:&Value)->bool{
    rules.as_object().is_some_and(|set|!set.is_empty()&&set.iter().all(|(key,value)|match key.as_str(){
        "delegate"|"relay"|"conclude"=>value.is_boolean(),
        "depth"=>value.as_u64().is_some_and(|depth|(1..=3).contains(&depth)),
        _=>false,
    }))
}
/// The catalog for an existing member. The helper resolves the runtime; no arbitrary native method or runtime is accepted.
#[tauri::command]
pub async fn team_models(context:State<'_,Context>,room_id:String,member:String,agent:String)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||!team_name(&member)||agent.is_empty()||agent.len()>32||!agent.bytes().all(|v|v.is_ascii_lowercase()||v.is_ascii_digit()||v==b'-'){
            return Err(OperationError::new("teams","invalid_params",false));
        }
        preflight(&c)?;
        process::local_control(&c.state,"team/models",json!({"roomId":room_id,"member":member,"agent":agent})).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
/// The members of a room as they now are, and its rules when they are given. Seating is the same request on the
/// helper, so the list goes back whole even when only a rule changed.
#[tauri::command]
pub async fn team_members(context:State<'_,Context>,room_id:String,members:Value,rules:Option<Value>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||members.as_array().is_none_or(|listed|listed.is_empty()||listed.len()>8)||rules.as_ref().is_some_and(|rules|!team_rules(rules)){
            return Err(OperationError::new("teams","invalid_params",false));
        }
        preflight(&c)?;
        let mut params=json!({"roomId":room_id,"members":members});
        if let Some(rules)=rules{params["rules"]=rules;}
        process::local_control(&c.state,"team/members",params).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
/// Forgets one thing that waits for a member to be free, or all of it. Nothing is started by this.
#[tauri::command]
pub async fn team_unqueue(context:State<'_,Context>,room_id:String,member:String,id:Option<String>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||!team_name(&member)||id.as_deref().is_some_and(|id|!team_ref(id)){return Err(OperationError::new("teams","invalid_params",false))}
        preflight(&c)?;
        let mut params=json!({"roomId":room_id,"member":member});
        if let Some(id)=id{params["id"]=json!(id);}
        process::local_control(&c.state,"team/unqueue",params).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
/// Forgets an ask that was not started because of a rule, or all of them. Whether one is started after all is
/// decided on a phone: this command has no way to ask for that (`start` is never anything but false).
#[tauri::command]
pub async fn team_held_forget(context:State<'_,Context>,room_id:String,id:Option<String>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||id.as_deref().is_some_and(|id|!team_ref(id)){return Err(OperationError::new("teams","invalid_params",false))}
        preflight(&c)?;
        let mut params=json!({"roomId":room_id,"start":false});
        if let Some(id)=id{params["id"]=json!(id);}
        process::local_control(&c.state,"team/held",params).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
/// Turns down a member the lead proposed. Letting one join is done on a phone: this command has no way to ask for
/// that (`accept` is never anything but false).
#[tauri::command]
pub async fn team_proposal_decline(context:State<'_,Context>,room_id:String,id:String)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&room_id)||!team_ref(&id){return Err(OperationError::new("teams","invalid_params",false))}
        preflight(&c)?;
        process::local_control(&c.state,"team/proposal",json!({"roomId":room_id,"id":id,"accept":false})).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}
fn history_agent(agent:&str)->bool{!agent.is_empty()&&agent.len()<=32&&agent.bytes().all(|v|v.is_ascii_lowercase()||v.is_ascii_digit()||v==b'-')}
/// The agents installed on this computer, whose own sessions can be looked through.
#[tauri::command]
pub async fn agent_history_agents(context:State<'_,Context>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        preflight(&c)?;
        process::local_control(&c.state,"agents/history/agents",json!({})).map_err(|e|fail("history",e))
    }).await.map_err(join_error)?
}
fn history_text(value:&str,most:usize)->bool{!value.is_empty()&&value.len()<=most&&!value.chars().any(char::is_control)}
/// A page of the sessions another agent keeps of its own, begun with Pocket or in its command line, newest first;
/// each says whether it is a conversation here already, and in which team.
#[tauri::command]
pub async fn agent_history_list(context:State<'_,Context>,agent:String,cwd:Option<String>,cursor:Option<String>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !history_agent(&agent)||cwd.as_deref().is_some_and(|cwd|!history_text(cwd,4096))||cursor.as_deref().is_some_and(|cursor|!history_text(cursor,4096)){
            return Err(OperationError::new("history","invalid_params",false));
        }
        preflight(&c)?;
        let mut params=json!({"agent":agent});
        if let Some(cwd)=cwd{params["cwd"]=json!(cwd);}
        if let Some(cursor)=cursor{params["cursor"]=json!(cursor);}
        process::local_control(&c.state,"agents/history/list",params).map_err(|e|fail("history",e))
    }).await.map_err(join_error)?
}
/// Brings one of those sessions in as a conversation here, with what was said in it. One brought in already is
/// answered as the conversation it is.
#[tauri::command]
pub async fn agent_history_import(context:State<'_,Context>,agent:String,session_id:String,cwd:String,title:Option<String>,updated_at:Option<i64>)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !history_agent(&agent)||!history_text(&session_id,256)||!history_text(&cwd,4096)||title.as_deref().is_some_and(|title|!history_text(title,1024))
            ||updated_at.is_some_and(|at|at<=0){
            return Err(OperationError::new("history","invalid_params",false));
        }
        preflight(&c)?;
        let mut params=json!({"agent":agent,"sessionId":session_id,"cwd":cwd});
        if let Some(title)=title{params["title"]=json!(title);}
        if let Some(at)=updated_at{params["updatedAt"]=json!(at);}
        process::local_control(&c.state,"agents/history/import",params).map_err(|e|fail("history",e))
    }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn team_template_delete(context:State<'_,Context>,id:String)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if !team_id(&id){return Err(OperationError::new("teams","invalid_params",false))}
        preflight(&c)?;
        process::local_control(&c.state,"team/template/delete",json!({"id":id})).map_err(|e|fail("teams",e))
    }).await.map_err(join_error)?
}

#[derive(serde::Deserialize)]
#[serde(rename_all="camelCase",deny_unknown_fields)]
pub struct StorageCleanRequest {command_id:String,conversation_ids:Vec<String>,cache:bool}

#[tauri::command]
pub async fn assistant_storage_clean(context:State<'_,Context>,request:StorageCleanRequest)->Result<Value,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        if request.command_id.is_empty()||request.command_id.len()>256||request.conversation_ids.len()>256||
            request.conversation_ids.iter().any(|id|id.is_empty()||id.len()>256||id.chars().any(char::is_control))||
            request.command_id.chars().any(char::is_control)||(!request.cache&&request.conversation_ids.is_empty()) {
            return Err(OperationError::new("assistant_storage","invalid_params",false));
        }
        let _guard=c.operation.try_lock().map_err(|_|OperationError::new("assistant_storage","operation_busy",true))?;
        preflight(&c)?;
        process::local_control(&c.state,"assistant/storage/clean",json!({"commandId":request.command_id,"conversationIds":request.conversation_ids,"cache":request.cache})).map_err(|e|fail("assistant_storage",e))
    }).await.map_err(join_error)?
}

#[tauri::command]
pub async fn export_diagnostics(context:State<'_,Context>)->Result<String,OperationError>{
    let c=context.inner().clone();
    tauri::async_runtime::spawn_blocking(move||{
        let report=snapshot(&c);
        let clean=diagnostics(&report,storage::now());
        let root=storage::diagnostics_root().map_err(|e|fail("export",e))?;
        storage::private_dir(&root).map_err(|e|fail("export",e))?;
        let path=root.join(format!("diagnostics-{}.json",storage::now()));storage::atomic(&path,&clean).map_err(|e|fail("export",e))?;Ok(path.display().to_string())
    }).await.map_err(join_error)?
}

fn diagnostics(report:&Value,now:u64)->Value {
    // Export readiness, never URLs, device/route IDs, rooms, tokens or SSH data.
    let mut connection=report["connection"].clone();
    if let Some(object)=connection.as_object_mut(){object.remove("readyRouteIds");}
    let mut supervisor=report["supervisor"].clone();
    let mut installation=report["installation"].clone();
    if supervisor.is_object(){supervisor["upgrade"]=public_upgrade(&supervisor["upgrade"]);supervisor["startupFailure"]=public_startup_failure(&supervisor["startupFailure"]);}
    if installation.is_object(){
        installation["upgrade"]=public_upgrade(&installation["upgrade"]);
        installation["optionalIntegrations"]=crate::installed_integrations::public_status(&installation["optionalIntegrations"]);
    }
    let choices=|value:&Value,allowed:&[&str]|value.as_str().filter(|s|allowed.contains(s)).unwrap_or("unknown").to_owned();
    let routes:Vec<_>=report["routes"]["routeStatus"].as_array().map(Vec::as_slice).unwrap_or(&[]).iter().take(34).map(|r|json!({
        "kind":if r["id"]=="gateway"{"gateway".into()}else if r["id"]=="mdns"||r["kind"]=="discovery"||r["id"].as_str().is_some_and(|s|s.starts_with("mdns-")){"discovery".into()}else{choices(&r["kind"],&["lan","cloudflare","relay"])},
        "phase":choices(&r["phase"],&["configured","connecting","connected","reconnecting","ready","listening","failed","stopped","starting","advertising"]),
        "listenerReady":r["listenerReady"]==true,"outerConnected":r["outerConnected"]==true,"innerHandshake":r["innerHandshake"]==true,
        "activeSessions":r["activeSessions"].as_u64().unwrap_or(0),
        "failure":if r["failure"].is_object(){json!({"stage":choices(&r["failure"]["stage"],&["lan_bind","mdns_start","mdns_service","mdns_register","mdns_announce","mdns_monitor","network_inventory"]),"code":choices(&r["failure"]["code"],&["listener_bind_failed","discovery_bind_failed","discovery_multicast_failed","discovery_queue_full","discovery_stopped","discovery_invalid_service","discovery_announcement_unconfirmed","discovery_failed","network_inventory_failed"]),"osCode":r["failure"]["osCode"].as_i64()})}else{Value::Null}})).collect();
    json!({"schema":3,"version":env!("CARGO_PKG_VERSION"),"exportedAt":now,"remoteEnabled":report["desired"],"supervisor":supervisor,"connection":connection,"installation":installation,"issues":report["issues"],"operationFailures":crate::operation_failures::public_history(&report["operationFailures"]),"updates":report["updates"],"assistantReadiness":{"ready":report["assistantReadiness"]["ready"]==true,"runtimeReady":report["assistantReadiness"]["runtimeReady"]==true},"runtimeReadiness":pocket_desktop_runtime::diagnostics::public_readiness(&report["runtimeReadiness"]),"runtimeCount":report["processes"].as_array().map(Vec::len).unwrap_or(0),"pairedDevices":report["devices"].as_array().map(Vec::len).unwrap_or(0),"startup":report["startup"],"startupStatus":choices(&report["startupStatus"],&["pending","known","unknown","requires_approval"]),"routeStatus":routes,
        "routePolicy":choices(&report["routes"]["policy"],&["automatic","lan","public"]),
        "tunnel":{"phase":choices(&report["connectivity"]["phase"],&["starting","stopped","stopping","failed","waiting_network","tunnel_connected"]),"enabled":report["connectivity"]["enabled"]==true,"mode":choices(&report["connectivity"]["mode"],&["off","quick","fixed"]),"hasPublicAddress":report["connectivity"]["publicUrl"].as_str().is_some_and(|s|!s.is_empty()),"updatedAt":report["connectivity"]["updatedAt"].as_u64()}})
}

#[cfg(test)]
mod tests {
    #[test]
    fn automatic_startup_polling_never_dispatches_or_renews_expired_script_checks() {
        let state=crate::test_support::tempdir();
        let c=super::Context::new(state.path().into(),state.path().into());
        for _ in 0..3 {
            assert_eq!(super::startup_enabled(&c).unwrap(),None);
            assert_eq!(super::startup_cache_status(&c),"unknown");
            let mut cache=c.startup_cache.lock().unwrap();
            assert!(!cache.in_flight,"A passive dashboard read must never dispatch a script");
            cache.checked_at=Some(std::time::Instant::now()-std::time::Duration::from_secs(61));
        }
    }
    #[test]
    fn expired_startup_success_is_unknown_instead_of_claiming_disabled_or_current() {
        let state=crate::test_support::tempdir();
        let c=super::Context::new(state.path().into(),state.path().into());
        {
            let mut cache=c.startup_cache.lock().unwrap();
            cache.enabled=Some(true);
            cache.checked_at=Some(std::time::Instant::now()-std::time::Duration::from_secs(61));
        }
        assert_eq!(super::startup_cache_status(&c),"unknown");
        assert_eq!(super::startup_enabled(&c).unwrap(),None);
        assert!(!c.startup_cache.lock().unwrap().in_flight);
    }
    #[test]
    fn former_start_failure_clears_only_after_verified_helper_recovery(){
        let state=crate::test_support::tempdir();
        let context=super::Context::new(state.path().to_owned(),state.path().to_owned());
        let original=super::OperationError::new("startup","control_start_failed",true);
        *context.control_start_error.lock().unwrap()=Some(original.clone());
        let mut issues=Vec::new();
        super::project_control_start_error(&context,false,&mut issues);
        assert_eq!(issues[0].operation_id,original.operation_id);
        issues.clear();
        super::project_control_start_error(&context,true,&mut issues);
        assert!(issues.is_empty());
        assert!(context.control_start_error.lock().unwrap().is_none());
        super::project_control_start_error(&context,false,&mut issues);
        assert!(issues.is_empty(),"a previous failure must not return after recovery");
    }
    use super::*;
    #[test]
    fn manual_start_failure_preserves_specific_path_and_permission_classification(){
        let redirected=control_start_failure(storage::RedirectedPath.into());assert_eq!(redirected.code,"path_redirected");
        let denied=control_start_failure(std::io::Error::from_raw_os_error(5).into());assert_eq!(denied.code,"permission_denied");assert_eq!(denied.os_code,Some(5));
        let generic=control_start_failure(anyhow::anyhow!("Fixture generic start"));assert_eq!(generic.code,"control_start_failed");
    }
    #[test]
    fn explicit_startup_query_is_single_flight_and_passive_reads_never_retry_failure(){
        use std::sync::{mpsc,atomic::{AtomicUsize,Ordering}};
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        let (release_tx,release_rx)=mpsc::channel();let (started_tx,started_rx)=mpsc::channel();
        let calls=Arc::new(AtomicUsize::new(0));let worker_calls=calls.clone();let worker=c.clone();
        let thread=std::thread::spawn(move||check_startup_with(&worker,||{
            worker_calls.fetch_add(1,Ordering::SeqCst);started_tx.send(()).unwrap();
            release_rx.recv_timeout(Duration::from_secs(2)).unwrap();Err(OperationError::new("startup","login_task_status_failed",true))
        }));
        started_rx.recv_timeout(Duration::from_secs(2)).unwrap();
        assert_eq!(startup_cache_status(&c),"pending");assert_eq!(startup_cached(&c).unwrap(),None);
        assert_eq!(check_startup_with(&c,||panic!("Duplicate optional query")).unwrap_err().code,"operation_busy");
        release_tx.send(()).unwrap();
        assert_eq!(thread.join().unwrap().unwrap_err().code,"login_task_status_failed");
        assert_eq!(startup_cache_status(&c),"unknown");
        for _ in 0..3{assert_eq!(startup_cached(&c).unwrap_err().code,"login_task_status_failed");}
        assert_eq!(calls.load(Ordering::SeqCst),1);
        c.startup_cache.lock().unwrap().checked_at=Some(Instant::now()-Duration::from_secs(61));
        for _ in 0..3{assert_eq!(startup_cached(&c).unwrap(),None);assert!(!c.startup_cache.lock().unwrap().in_flight);}
        // Expired failure does not disable another explicit user request.
        assert!(check_startup_with(&c,||{calls.fetch_add(1,Ordering::SeqCst);Ok(true)}).unwrap());
        assert_eq!(calls.load(Ordering::SeqCst),2);assert_eq!(startup_cached(&c).unwrap(),Some(true));
    }
    #[test]
    fn startup_readback_and_invalidation_never_turn_unknown_into_success(){
        for value in [json!({}),json!({"enabled":false}),json!({"enabled":true,"registered":false}),json!({"enabled":"false","registered":true})]{assert!(startup_readback(&value).is_err());}
        assert!(!startup_readback(&json!({"enabled":false,"registered":false})).unwrap());
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        check_startup_with(&c,||Ok(true)).unwrap();assert_eq!(startup_cache_status(&c),"known");
        invalidate_startup(&c);assert_eq!(startup_cached(&c).unwrap(),None);assert_eq!(startup_cache_status(&c),"unknown");
    }
    #[test]
    fn login_approval_is_fresh_evidence_without_claiming_enabled_or_retrying_registration(){
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        let pending=json!({"enabled":false,"registered":true,"requiresApproval":true});
        assert!(!check_startup_with(&c,||startup_observe(&c,&pending).map_err(|e|fail("startup",e))).unwrap());
        assert_eq!(startup_cache_status(&c),"requires_approval");
        assert_eq!(startup_cached(&c).unwrap(),Some(false));
        c.startup_cache.lock().unwrap().checked_at=Some(Instant::now()-Duration::from_secs(61));
        assert_eq!(startup_cache_status(&c),"unknown");assert_eq!(startup_cached(&c).unwrap(),None);
        let enabled=json!({"enabled":true,"registered":true,"requiresApproval":false});
        assert!(check_startup_with(&c,||startup_observe(&c,&enabled).map_err(|e|fail("startup",e))).unwrap());
        assert_eq!(startup_cache_status(&c),"known");
        for invalid in [json!({"enabled":true,"registered":true,"requiresApproval":true}),json!({"enabled":false,"registered":false,"requiresApproval":true}),json!({"enabled":false,"registered":true,"requiresApproval":"yes"})] {
            assert!(startup_observe(&c,&invalid).is_err());
        }
        invalidate_startup(&c);assert!(!c.startup_cache.lock().unwrap().requires_approval);
    }
    #[test]
    fn optional_task_scheduler_status_failure_does_not_block_manual_enable(){
        let state=crate::test_support::tempdir();storage::set_desired(state.path(),false).unwrap();
        let mut calls=Vec::new();
        set_remote_desired(state.path(),true,|action|{calls.push(action.to_owned());if action=="Status"{anyhow::bail!("Fixture optional Task Scheduler failure")};Ok(json!({"requested":true,"runtimeVerification":"pending"}))}).unwrap();
        assert_eq!(calls,vec!["Start"]);assert!(storage::desired(state.path()));
    }
    #[test]
    fn manual_control_request_never_enables_remote_or_claims_ready(){
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        let mut launches=0;
        let result=start_control_with(&c,false,||{launches+=1;Ok(())}).unwrap();
        assert_eq!(result["state"],"start_requested");assert_eq!(result["runtimeVerification"],"pending");
        assert!(!storage::control(state.path()).join("desired.json").exists());
        let repeated=start_control_with(&c,false,||{launches+=1;Ok(())}).unwrap();
        assert_eq!(launches,1);assert_eq!(repeated["requested"],false);
        storage::set_desired(state.path(),false).unwrap();let before=std::fs::read(storage::control(state.path()).join("desired.json")).unwrap();
        start_control_with(&c,false,||Ok(())).unwrap();
        assert_eq!(before,std::fs::read(storage::control(state.path()).join("desired.json")).unwrap());
    }
    #[test]
    fn explicit_start_retry_is_not_swallowed_by_a_previous_pending_request(){
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        start_control_with(&c,false,||Ok(())).unwrap();
        assert!(start_control_with(&c,true,||anyhow::bail!("Fixture child already exited")).is_err());
        let result=start_control_with(&c,false,||Ok(())).unwrap();assert_eq!(result["requested"],true);
    }
    #[test]
    fn automatic_recovery_dispatches_once_per_deadline_without_changing_preference(){
        let state=crate::test_support::tempdir();let c=Context::new(state.path().into(),state.path().into());
        storage::set_desired(state.path(),true).unwrap();
        let path=storage::control(state.path()).join("desired.json");let before=std::fs::read(&path).unwrap();
        let report=json!({"desired":true,"installation":{"consistent":true,"installedGeneration":"a".repeat(64)},"supervisor":{"updatedAt":0}});
        let mut launches=0;
        for now in [100,104,105,105,106,115,145,174,175,200]{
            advance_background_recovery(&c,&report,now,||{launches+=1;Ok(json!({"requested":true}))});
        }
        assert_eq!(launches,3);assert_eq!(c.background_recovery.lock().unwrap().phase,"exhausted");
        assert_eq!(std::fs::read(&path).unwrap(),before);
        manual_control_attempt(&c,||Ok(json!({"requested":true}))).unwrap();
        assert_eq!(c.background_recovery.lock().unwrap().attempts,0);
        assert_eq!(c.background_recovery.lock().unwrap().phase,"starting");
        assert_eq!(std::fs::read(&path).unwrap(),before);
    }
    #[test]
    fn launch_failure_projection_validates_fixed_codes_and_never_leaks_raw_errors(){
        for (phase,code) in [("tray_verify","tray_verification_failed"),("tray_spawn","tray_spawn_failed"),("helper_spawn","helper_spawn_failed")]{
            let value=json!({"schema":1,"operationId":"12345678-1234-4234-8234-123456789abc","supervisorPid":42,"runtimeGeneration":"a".repeat(64),"time":1794316209000u64,"phase":phase,"code":code,"osCode":5,"retryable":true});
            let safe=public_launch_failure(&value);assert_eq!(safe["code"],code);assert_eq!(safe["osCode"],5);
            for (key,invalid) in [("phase",json!("PRIVATE")),("code",json!("PRIVATE")),("supervisorPid",json!(0)),("rawError",json!("PRIVATE"))]{
                let mut bad=value.clone();bad[key]=invalid;assert_eq!(public_launch_failure(&bad),Value::Null);
            }
        }
    }
    #[test]
    fn startup_failure_projection_keeps_fixed_fields_without_liveness_claims(){
        let value=json!({"schema":1,"operationId":"12345678-1234-4234-8234-123456789abc","pid":42,"runtimeGeneration":"a".repeat(64),"time":1794316209000u64,"phase":"config","code":"config_load_failed","osCode":5,"privatePath":"fixture-private"});
        let safe=public_startup_failure(&value);assert_eq!(safe["code"],"config_load_failed");assert_eq!(safe["osCode"],5);
        assert!(!safe.to_string().contains("fixture-private"));
        let mut bad=value;bad["phase"]=json!("private-phase");assert_eq!(public_startup_failure(&bad),Value::Null);
    }

    #[test]
    fn upgrade_projection_preserves_only_boolean_bridge_restart_evidence(){
        for expected in [true,false]{
            let safe=public_upgrade(&json!({"phase":"complete","bridgeRestartRequired":expected,"privatePath":"fixture-private"}));
            assert_eq!(safe["bridgeRestartRequired"],expected);
            assert!(!safe.to_string().contains("fixture-private"));
        }
        for invalid in [Value::Null,json!("true"),json!(1),json!({"required":true})]{
            assert_eq!(public_upgrade(&json!({"bridgeRestartRequired":invalid}))["bridgeRestartRequired"],Value::Null);
        }
        assert_eq!(public_upgrade(&json!({}))["bridgeRestartRequired"],Value::Null);
    }

    #[test]
    fn startup_failure_projection_keeps_handoff_and_assistant_restore_pairs(){
        for (phase,code) in [("handoff","handoff_recovery_failed"),("assistant_restore","assistant_restore_failed")]{
            let mut value=json!({"schema":1,"operationId":"12345678-1234-4234-8234-123456789abc","pid":42,"time":1794316209000u64,"phase":phase,"code":code,"privatePath":"fixture-private"});
            let safe=public_startup_failure(&value);
            assert_eq!(safe["phase"],phase);assert_eq!(safe["code"],code);
            assert!(!safe.to_string().contains("fixture-private"));
            value["code"]=json!("config_load_failed");assert_eq!(public_startup_failure(&value),Value::Null);
        }
    }

    #[test]
    fn missing_required_config_is_distinct_from_absent_optional_heartbeat(){
        let state=crate::test_support::tempdir();
        let error=read_required_config(state.path()).unwrap_err();
        assert_eq!(error.stage,"state_read");assert_eq!(error.code,"state_config_missing");assert!(error.os_code.is_some());
        assert!(optional_state::<supervisor::Status>(&state.path().join("desktop/supervisor.json")).unwrap().is_none());
        assert!(!serde_json::to_string(&error).unwrap().contains(&state.path().display().to_string()));
    }
    #[test]
    fn invalid_required_config_preserves_its_bytes_and_reports_state_read(){
        let state=crate::test_support::tempdir();let path=state.path().join("config.json");
        std::fs::write(&path,b"fixture-invalid").unwrap();
        let error=read_required_config(state.path()).unwrap_err();assert_eq!(error.code,"state_config_invalid");
        assert_eq!(std::fs::read(&path).unwrap(),b"fixture-invalid");
    }

    #[test]
    fn diagnostics_omit_private_upgrade_journal_paths(){
        let upgrade=json!({"operationId":"operation","phase":"waiting_restart","installRoot":"private-root",
            "stateDirectory":"private-state","checkpoint":{"savedSha256":"private-checkpoint"}});
        let report=json!({"supervisor":{"upgrade":upgrade},"installation":{"upgrade":upgrade},
            "routes":{"routeStatus":[{"id":"mdns-private-address","kind":"discovery","phase":"failed"}]}});
        let safe=diagnostics(&report,100);
        assert_eq!(safe["supervisor"]["upgrade"]["phase"],"waiting_restart");
        assert_eq!(safe["installation"]["upgrade"]["operationId"],"operation");
        assert_eq!(safe["routeStatus"][0]["kind"],"discovery");
        assert!(!safe.to_string().contains("private-"));
    }

    #[test]
    fn diagnostics_keep_readiness_without_route_secrets_or_addresses(){
        let report=json!({"connection":{"phase":"setup_required","configuredRoutes":0,"usableRoutes":0,"readyRouteIds":["secret-id"]},"routes":{"policy":"automatic","routeStatus":[{"id":"secret-id","kind":"relay","phase":"connecting","endpoint":"wss://secret-host/private","listenerReady":false}]},"connectivity":{"phase":"starting","mode":"quick","enabled":true,"publicUrl":"wss://secret-host","token":"secret-token"}});
        let safe=diagnostics(&report,100);
        assert_eq!(safe["connection"]["phase"],"setup_required");
        assert_eq!(safe["routeStatus"][0]["phase"],"connecting");
        assert_eq!(safe["tunnel"]["hasPublicAddress"],true);
        assert!(!safe.to_string().contains("secret-"));
    }

    #[test]
    fn disable_persists_without_querying_unavailable_startup() {
        let state=crate::test_support::tempdir();
        storage::set_desired(state.path(),true).unwrap();
        let mut calls=Vec::new();
        let result=set_remote_desired(state.path(),false,|action|{
            calls.push(action.to_owned());
            anyhow::bail!("Fixture startup unavailable")
        });
        let desired:storage::Desired=storage::read(&storage::control(state.path()).join("desired.json")).unwrap();
        assert!(!desired.enabled,"disable must persist even when startup inspection would fail");
        assert!(result.is_ok());
        assert!(calls.is_empty(),"disable must not inspect or start a scheduled task");
    }

    #[test]
    fn enable_status_failure_preserves_desired_file() {
        let state=crate::test_support::tempdir();
        storage::set_desired(state.path(),false).unwrap();
        let path=storage::control(state.path()).join("desired.json");
        let before=std::fs::read(&path).unwrap();
        let mut calls=Vec::new();
        let error=set_remote_desired(state.path(),true,|action|{
            calls.push(action.to_owned());
            anyhow::bail!("Fixture task drift")
        }).unwrap_err();
        assert_eq!(std::fs::read(path).unwrap(),before);
        assert_eq!(calls,vec!["Start"]);
        assert_eq!(error.stage,"startup");
        assert_eq!(error.code,"control_start_failed");
        assert!(!error.message.contains("Fixture"));
    }

    #[test]
    fn enable_start_failure_restores_previous_desired_value() {
        for previous in [false,true] {
            let state=crate::test_support::tempdir();
            storage::set_desired(state.path(),previous).unwrap();
            let mut calls=Vec::new();
            let error=set_remote_desired(state.path(),true,|action|{
                calls.push(action.to_owned());
                if action=="Start" {
                    assert!(storage::desired(state.path()),"enable must be persisted before Start");
                    anyhow::bail!("Fixture start failed")
                }
                Ok(json!({"registered":true,"enabled":true}))
            }).unwrap_err();
            assert_eq!(storage::desired(state.path()),previous);
            assert_eq!(calls,vec!["Start"]);
            assert_eq!(error.stage,"startup");
        }
    }

    #[test]
    fn repeated_enable_keeps_desired_enabled() {
        let state=crate::test_support::tempdir();
        storage::set_desired(state.path(),false).unwrap();
        for _ in 0..2 {
            let mut calls=Vec::new();
            set_remote_desired(state.path(),true,|action|{
                calls.push(action.to_owned());
                if action=="Start" {assert!(storage::desired(state.path()));}
                Ok(json!({"registered":true,"enabled":true}))
            }).unwrap();
            assert_eq!(calls,vec!["Start"]);
            assert!(storage::desired(state.path()));
        }
    }

    #[test]
    fn repeated_enable_does_not_reset_startup_deadline() {
        let state=crate::test_support::tempdir();
        storage::set_desired(state.path(),true).unwrap();
        let path=storage::control(state.path()).join("desired.json");
        storage::atomic(&path,&storage::Desired{enabled:true,changed_at:100}).unwrap();
        let before=std::fs::read(&path).unwrap();
        for _ in 0..2 {
            set_remote_desired(state.path(),true,|_|Ok(json!({"registered":true,"enabled":true}))).unwrap();
            assert_eq!(std::fs::read(&path).unwrap(),before,"repeated enable must not extend the original startup deadline");
        }
    }
}

#[tauri::command]
pub async fn configure_routes(context:State<'_,Context>,preferences:Value)->Result<Value,OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
  let result=(||{
  let _guard=c.operation.try_lock().map_err(|_|OperationError::new("route_lock","route_operation_busy",true))?;preflight(&c)?;
  let dir=prepare_route_directory(&c.state)?;
  let _route_guard=storage::Lock::acquire(&dir.join("routes.lock")).map_err(|e|fail("route_lock",e))?;
  let file=dir.join(format!("route-request-{}-{}.json",std::process::id(),std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_nanos()));
  storage::atomic(&file,&preferences).map_err(|e|fail("route_request_write",e))?;
  let result=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"routes/configure",&["--config",&file.to_string_lossy()]).map_err(|e|fail("route_apply",e));
  let _=std::fs::remove_file(&file);result
  })();crate::operation_failures::record_result(&c,result)
 }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn configure_relay(context:State<'_,Context>,url:String)->Result<Value,OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
  let result=(||{
  let _guard=c.operation.try_lock().map_err(|_|OperationError::new("route_lock","route_operation_busy",true))?;preflight(&c)?;
  let dir=prepare_route_directory(&c.state)?;
  let _routes=storage::Lock::acquire(&dir.join("routes.lock")).map_err(|e|fail("route_lock",e))?;
  let config:Value=storage::read(&c.state.join("config.json")).map_err(|e|fail("route_prepare",e))?;
  let report=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"routes/read",&[]).map_err(|e|fail("routes_read",e))?;
  let preferences=connection::relay_preferences(&report["routePreferences"],&url,config["room"].as_str().unwrap_or(""))?;
  let file=dir.join(format!("relay-request-{}-{}.json",std::process::id(),storage::now()));
  storage::atomic(&file,&preferences).map_err(|e|fail("route_request_write",e))?;
  let result=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"routes/configure",&["--config",&file.to_string_lossy()]).map_err(|e|fail("route_apply",e));
  let _=std::fs::remove_file(file);result
  })();crate::operation_failures::record_result(&c,result)
 }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn open_codex(context:State<'_,Context>)->Result<(),OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
  preflight(&c)?;
  #[cfg(target_os = "macos")]
  return pocket_desktop_runtime::macos::open_codex().map_err(|e|fail("runtime",e));
  #[cfg(not(target_os = "macos"))]
  {let root=storage::install_root().map_err(|e|fail("installation",e))?;
  let mut command=Command::new(root.join("pocket-launcher.exe"));command.arg("--pocket-desktop");process::hidden(&mut command);command.spawn().map_err(|e|fail("runtime",e.into()))?;Ok(())
  }
 }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn configure_connectivity(context:State<'_,Context>,request:pocket_desktop_runtime::connectivity::ConnectivityRequest)->Result<Value,OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
  let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;preflight(&c)?;
  let manager=pocket_desktop_runtime::connectivity::ConnectivityManager::new(storage::control(&c.state).join("connectivity"),c.bin.clone()).map_err(|e|fail("connectivity",e))?;
  if request.enabled {ensure_gateway(&c,&request.gateway_url)?;}
  manager.configure(request).map_err(|e|fail("connectivity",e))?;Ok(json!(manager.status()))
 }).await.map_err(join_error)?
}
#[tauri::command]
pub async fn cloudflare_accounts(token:String)->Result<Value,OperationError>{tauri::async_runtime::spawn_blocking(move||pocket_desktop_runtime::connectivity::cloudflare::cloudflare_accounts(&token).map(|v|json!(v)).map_err(|e|fail("cloudflare",e))).await.map_err(join_error)?}
#[tauri::command]
pub async fn cloudflare_zones(token:String,account_id:String)->Result<Value,OperationError>{tauri::async_runtime::spawn_blocking(move||pocket_desktop_runtime::connectivity::cloudflare::cloudflare_zones(&token,&account_id).map(|v|json!(v)).map_err(|e|fail("cloudflare",e))).await.map_err(join_error)?}
#[tauri::command]
pub async fn setup_fixed(context:State<'_,Context>,request:pocket_desktop_runtime::connectivity::cloudflare::FixedTunnelRequest)->Result<Value,OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;preflight(&c)?;ensure_gateway(&c,&request.gateway_url)?;pocket_desktop_runtime::connectivity::cloudflare::setup_fixed(&storage::control(&c.state).join("connectivity"),request).map(|v|json!(v)).map_err(|e|fail("cloudflare",e))}).await.map_err(join_error)?
}

#[tauri::command]
pub async fn detect_lan()->Result<Value,OperationError>{
 tauri::async_runtime::spawn_blocking(move||{
  pocket_desktop_runtime::network::interfaces().map(|rows|json!(rows)).map_err(|e|fail("network",e.into()))
 }).await.map_err(join_error)?
}

#[tauri::command]
pub async fn session_preferences_update(context:State<'_,Context>,mode:String,known_revision:u64,command_id:String)->Result<Value,OperationError>{
 let c=context.inner().clone();tauri::async_runtime::spawn_blocking(move||{
  let _guard=c.operation.try_lock().map_err(|_|OperationError::new("desktop","operation_busy",true))?;preflight(&c)?;
  if !["desktop","cli"].contains(&mode.as_str())||command_id.is_empty()||command_id.len()>128{return Err(OperationError::new("session","invalid_params",false))}
  process::local_control(&c.state,"session/preferences/update",json!({"mode":mode,"knownRevision":known_revision,"commandId":command_id})).map_err(|e|fail("session",e))
 }).await.map_err(join_error)?
}

fn prepare_route_directory(state:&Path)->Result<PathBuf,OperationError>{
 let directory=storage::control(state);
 storage::private_dir(&directory).map_err(|e|fail("route_prepare",e))?;
 Ok(directory)
}

#[cfg(test)]
mod route_prepare_tests {
 use super::*;
 #[cfg(windows)]
 #[test]
 fn preparation_failure_preserves_existing_state_and_does_not_dispatch_a_request(){
  let state=crate::test_support::tempdir();
  let occupied=storage::control(state.path());std::fs::write(&occupied,b"fixture existing file").unwrap();
  let error=prepare_route_directory(state.path()).unwrap_err();
  assert_eq!(error.stage,"route_prepare");assert!(!error.retryable);
  assert!(error.message.contains("被文件占用"));
  assert_eq!(std::fs::read(&occupied).unwrap(),b"fixture existing file");
  assert_eq!(std::fs::read_dir(state.path()).unwrap().count(),1);
 }
 #[test]
 fn preparation_creates_private_directory_and_supports_repeated_route_changes(){
  let state=crate::test_support::tempdir();
  let dir=prepare_route_directory(state.path()).unwrap();
  let path=dir.join("route-request-fixture.json");
  storage::atomic(&path,&json!({"policy":"lan"})).unwrap();
  assert_eq!(prepare_route_directory(state.path()).unwrap(),dir);
  let value:Value=storage::read(&path).unwrap();assert_eq!(value["policy"],"lan");
 }
}

fn ensure_gateway(c:&Context,url:&str)->Result<(),OperationError>{
 let gateway=pocket_desktop_runtime::connectivity::gateway(url).map_err(|e|fail("route_prepare",e))?;
 let dir=prepare_route_directory(&c.state)?;
 let _guard=storage::Lock::acquire(&dir.join("routes.lock")).map_err(|e|fail("route_lock",e))?;
 let report=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"routes/read",&[]).map_err(|e|fail("routes_read",e))?;
 let mut prefs=report["routePreferences"].clone();
 let bind=format!("{}:{}",gateway.host_str().unwrap_or("127.0.0.1"),gateway.port().unwrap_or(17892));
 if prefs["gateway"]["bind"]==bind{return Ok(())}
 prefs["gateway"]=json!({"bind":bind});
 let file=dir.join(format!("gateway-request-{}.json",std::process::id()));storage::atomic(&file,&prefs).map_err(|e|fail("route_request_write",e))?;
 let result=process::agent(&c.bin.join(pocket_desktop_runtime::platform::file("pocket-agent.exe")),&c.state,"routes/configure",&["--config",&file.to_string_lossy()]).map_err(|e|fail("route_apply",e));let _=std::fs::remove_file(file);result.map(|_|())
}

#[cfg(test)]
mod activity_tests {
    use super::*;
    #[test]
    fn the_tray_says_how_many_tasks_run_only_when_some_do(){
        assert_eq!(tray_tooltip("连接线路已就绪",&json!({"activeTurns":2})),"Codex Pocket · 连接线路已就绪 · 2 个任务运行中");
        assert_eq!(tray_tooltip("连接线路已就绪",&json!({"activeTurns":0})),"Codex Pocket · 连接线路已就绪");
        assert_eq!(tray_tooltip("远程连接已暂停",&Value::Null),"Codex Pocket · 远程连接已暂停");
    }
    #[test]
    fn activity_is_reported_only_from_a_fresh_reading_of_a_verified_helper(){
        let now=1_800_000_000;
        let status=json!({"lifecycle":{"observedAt":now-2,"activeTurns":3,"pendingQuestions":1}});
        assert_eq!(activity(&status,true,now),json!({"observedAt":now-2,"activeTurns":3,"observedTurns":null,"pendingQuestions":1}));
        // An unverified reading still says what was seen running.
        let partial=json!({"lifecycle":{"observedAt":now,"activeTurns":null,"observedActiveTurns":2,"pendingQuestions":0}});
        assert_eq!(activity(&partial,true,now),json!({"observedAt":now,"activeTurns":null,"observedTurns":2,"pendingQuestions":0}));
        // The helper's own "could not verify" (null) is passed on as it is, never turned into a zero.
        assert_eq!(activity(&json!({"lifecycle":{"observedAt":now,"activeTurns":null,"pendingQuestions":0}}),true,now)["activeTurns"],Value::Null);
        assert_eq!(activity(&status,false,now),Value::Null);
        assert_eq!(activity(&json!({"lifecycle":{"observedAt":now-600,"activeTurns":3}}),true,now),Value::Null);
        assert_eq!(activity(&Value::Null,true,now),Value::Null);
    }
    #[test]
    fn keeping_awake_is_off_until_written_and_reads_back(){
        let root=tempfile::tempdir().unwrap();
        assert!(!keep_awake_enabled(root.path()));
        storage::private_dir(&storage::control(root.path())).unwrap();
        storage::atomic(&keep_awake_path(root.path()),&KeepAwake{enabled:true}).unwrap();
        assert!(keep_awake_enabled(root.path()));
        storage::atomic(&keep_awake_path(root.path()),&KeepAwake{enabled:false}).unwrap();
        assert!(!keep_awake_enabled(root.path()));
    }
    #[test]
    fn only_an_export_that_lies_in_the_diagnostics_folder_is_shown(){
        let root=tempfile::tempdir().unwrap();
        let file=root.path().join("diagnostics-1800000000.json");
        std::fs::write(&file,b"{}").unwrap();
        assert_eq!(exported_diagnostics(root.path(),&file),Some(file.clone()));
        // Not there, not named as an export, or somewhere else: nothing is opened.
        assert_eq!(exported_diagnostics(root.path(),&root.path().join("diagnostics-1800000001.json")),None);
        std::fs::write(root.path().join("notes.json"),b"{}").unwrap();
        assert_eq!(exported_diagnostics(root.path(),&root.path().join("notes.json")),None);
        std::fs::write(root.path().join("diagnostics-..json"),b"{}").unwrap();
        assert_eq!(exported_diagnostics(root.path(),&root.path().join("diagnostics-..json")),None);
        let other=tempfile::tempdir().unwrap();
        let elsewhere=other.path().join("diagnostics-1800000000.json");
        std::fs::write(&elsewhere,b"{}").unwrap();
        assert_eq!(exported_diagnostics(root.path(),&elsewhere),None);
        assert_eq!(exported_diagnostics(root.path(),&root.path().join("sub").join("..").join("diagnostics-1800000000.json")),None);
    }
    #[test]
    fn what_is_asked_of_a_team_is_checked_before_it_reaches_the_helper(){
        assert!(team_id("0f8c2a4e-7d1b-4c3a-9e5f-6b7a8c9d0e1f")&&!team_id("")&&!team_id("room/1")&&!team_id(&"a".repeat(65)));
        assert!(team_name("前端")&&team_name(&"名".repeat(24))&&!team_name("")&&!team_name(&"名".repeat(25))&&!team_name("a\nb"));
        assert!(team_ref("h-1")&&team_ref("held:0f8c_2a.4e")&&!team_ref("")&&!team_ref("a b")&&!team_ref("问")&&!team_ref(&"a".repeat(65)));
        for rules in [json!({"delegate":true,"relay":false,"conclude":true,"depth":3}),json!({"depth":1}),json!({"relay":true})]{assert!(team_rules(&rules),"{rules}");}
        // Nothing but the three switches and a depth of one to three: no rule can carry a request to start something.
        for rules in [json!({}),json!(null),json!([]),json!({"depth":0}),json!({"depth":4}),json!({"depth":"2"}),json!({"depth":2.5}),json!({"delegate":"yes"}),json!({"delegate":true,"start":true})]{
            assert!(!team_rules(&rules),"{rules}");
        }
    }
}
