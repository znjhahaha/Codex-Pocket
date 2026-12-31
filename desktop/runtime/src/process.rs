use anyhow::{bail,Context,Result};
use std::{io::Read,process::{Command,Stdio},thread,time::{Duration,Instant}};
/// A bounded, allowlisted failure. Never carries stderr, provider output or tokens.
#[derive(Debug)]
pub struct CommandFailure{pub code:&'static str,pub exit_code:Option<i32>}
impl std::fmt::Display for CommandFailure{fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result{
    if self.code=="control_timeout"{write!(f,"Local helper timed out")}else{write!(f,"Local helper failed: {} (exit code {:?})",self.code,self.exit_code)}
}}
impl std::error::Error for CommandFailure{}
fn safe_failure(bytes:&[u8],exit_code:Option<i32>)->CommandFailure{
    let value=serde_json::from_slice::<serde_json::Value>(bytes).unwrap_or_default();
    let code=match value["error"]["code"].as_str(){
        Some("invalid_params")=>"control_invalid_params",Some("version_conflict")=>"control_version_conflict",
        Some("unauthorized")=>"control_unauthorized",Some("unsupported_method"|"unsupported_protocol")=>"control_protocol_unsupported",
        Some("rejected")=>"control_rejected",Some("unsupported")=>"control_unsupported",Some("not_found")=>"control_not_found",
        Some("agent_not_installed")=>"agent_not_installed",Some("agent_adapter_missing")=>"agent_adapter_missing",
        Some("agent_start_failed")=>"agent_start_failed",Some("agent_auth_required")=>"agent_auth_required",_=>"control_failed"};
    CommandFailure{code,exit_code}
}
pub fn hidden(command:&mut Command){#[cfg(windows)]{use std::os::windows::process::CommandExt;command.creation_flags(0x08000000);}}
pub fn run_bounded(mut command:Command,seconds:u64)->Result<Vec<u8>>{
    // PowerShell 7's inherited PSModulePath can make Windows PowerShell load an
    // incompatible Security module. Let 5.1 construct its own standard paths.
    command.env_remove("PSModulePath");
    hidden(&mut command);command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    let mut child=command.spawn().context("Could not start local helper")?;
    let stdout=child.stdout.take().context("Missing output pipe")?;
    let reader=thread::spawn(move||{let mut bytes=Vec::new();stdout.take(1024*1024+1).read_to_end(&mut bytes).map(|_|bytes)});
    let deadline=Instant::now()+Duration::from_secs(seconds);
    let status=loop{
        if let Some(s)=child.try_wait()?{break s}
        if Instant::now()>=deadline{let _=child.kill();let _=child.wait();let _=reader.join();return Err(CommandFailure{code:"control_timeout",exit_code:None}.into())}
        thread::sleep(Duration::from_millis(40));
    };
    let bytes=reader.join().map_err(|_|anyhow::anyhow!("Output reader failed"))??;
    if bytes.len()>1024*1024{bail!("Local helper output exceeds limit")}
    if !status.success(){return Err(safe_failure(&bytes,status.code()).into())}
    Ok(bytes)
}
pub fn agent(binary:&std::path::Path,state:&std::path::Path,verb:&str,extra:&[&str])->Result<serde_json::Value>{
    if !["status","devices","pair","revoke","routes/read","routes/configure"].contains(&verb){bail!("Unsupported helper command")}
    crate::storage::plain(binary)?;crate::storage::plain(state)?;
    let mut c=Command::new(binary);if let Some(action)=verb.strip_prefix("routes/"){c.arg("routes").arg(action);}else{c.arg(verb);}
    c.arg("--state").arg(state).arg("--json").args(extra);
    Ok(serde_json::from_slice(&run_bounded(c,12)?).context("Helper response is not valid JSON")?)
}
#[cfg(windows)]
pub struct ChildJob(windows_sys::Win32::Foundation::HANDLE);
#[cfg(windows)]
impl ChildJob{
    pub fn new()->Result<Self>{unsafe{use windows_sys::Win32::System::JobObjects::*;let handle=CreateJobObjectW(std::ptr::null(),std::ptr::null());if handle.is_null(){bail!("Cannot create helper job")};let job=Self(handle);let mut info:JOBOBJECT_EXTENDED_LIMIT_INFORMATION=std::mem::zeroed();info.BasicLimitInformation.LimitFlags=JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;if SetInformationJobObject(handle,JobObjectExtendedLimitInformation,&info as *const _ as _,std::mem::size_of_val(&info) as u32)==0{bail!("Cannot protect helper lifetime")};Ok(job)}}
    pub fn assign(&self,child:&std::process::Child)->Result<()>{use std::os::windows::io::AsRawHandle;unsafe{if windows_sys::Win32::System::JobObjects::AssignProcessToJobObject(self.0,child.as_raw_handle())==0{bail!("Cannot attach owned helper to job")}};Ok(())}
}
#[cfg(windows)]impl Drop for ChildJob{fn drop(&mut self){unsafe{windows_sys::Win32::Foundation::CloseHandle(self.0);}}}

/// Current-user authenticated broker control. Never dispatches a native model request.
pub fn local_control(state:&std::path::Path,method:&str,params:serde_json::Value)->Result<serde_json::Value>{
    use std::io::Write;
    if !["status","diagnostics","devices","routes/read","assistant/status","assistant/prepare","assistant/storage/read","assistant/storage/clean","session/preferences/read","session/preferences/update","runtime/ensure","team/list","team/models","team/stop","team/members","team/unqueue","team/held","team/proposal","team/template/save","team/template/delete","agents/history/agents","agents/history/list","agents/history/import"].contains(&method){bail!("Unsupported desktop control method")}
    // An ask that was not started is only ever forgotten from here: starting it is decided on a phone.
    if method=="team/held"&&params.get("start")!=Some(&serde_json::Value::Bool(false)){bail!("Unsupported desktop control method")}
    // So is a member the lead proposed: it is turned down from here, and let in on a phone.
    if method=="team/proposal"&&params.get("accept")!=Some(&serde_json::Value::Bool(false)){bail!("Unsupported desktop control method")}
    // An agent's sessions are read by the agent itself, which may first have to be started, and one is brought in whole.
    let wait=if method.starts_with("agents/history/"){130}else{12};
    let mut file=crate::supervisor::maintenance::open_agent_private(&state.join("control.json"))?;
    let mut endpoint=Vec::new();Read::by_ref(&mut file).take(4097).read_to_end(&mut endpoint)?;
    if endpoint.len()>4096{bail!("Control endpoint exceeds limit")}
    let control:serde_json::Value=serde_json::from_slice(&endpoint)?;
    if control["protocol"]!=1{bail!("Unknown local control protocol")}
    let port=control["port"].as_u64().filter(|p|*p>0&&*p<=65535).context("Invalid control port")? as u16;
    let token=control["token"].as_str().filter(|t|!t.is_empty()&&t.len()<=256).context("Missing local authentication")?;
    let mut socket=std::net::TcpStream::connect_timeout(&std::net::SocketAddr::from(([127,0,0,1],port)),Duration::from_secs(2))?;
    socket.set_read_timeout(Some(Duration::from_secs(wait)))?;socket.set_write_timeout(Some(Duration::from_secs(2)))?;
    let bytes=serde_json::to_vec(&serde_json::json!({"token":token,"method":method,"params":params}))?;
    if bytes.len()>65536{bail!("Control request exceeds limit")}
    socket.write_all(&(bytes.len() as u32).to_be_bytes())?;socket.write_all(&bytes)?;
    let mut size=[0u8;4];socket.read_exact(&mut size)?;let size=u32::from_be_bytes(size) as usize;
    if size>1024*1024{bail!("Control response exceeds limit")}
    let mut bytes=vec![0;size];socket.read_exact(&mut bytes)?;
    let reply:serde_json::Value=serde_json::from_slice(&bytes)?;
    if reply.get("error").is_some(){return Err(safe_failure(&bytes,None).into())}
    reply.get("result").cloned().context("Invalid local control response")
}

#[cfg(test)]mod control_tests{
 use super::*;use serde_json::json;use std::io::Write;
 #[test]fn local_preferences_use_authenticated_bounded_broker_protocol(){
  let state=crate::test_support::tempdir();let listener=std::net::TcpListener::bind("127.0.0.1:0").unwrap();
  crate::storage::private_dir(state.path()).unwrap();
  crate::storage::atomic(&state.path().join("control.json"),&json!({"protocol":1,"port":listener.local_addr().unwrap().port(),"token":"fixture-secret"})).unwrap();
  let worker=thread::spawn(move||{let(mut socket,_)=listener.accept().unwrap();let mut n=[0;4];socket.read_exact(&mut n).unwrap();let mut bytes=vec![0;u32::from_be_bytes(n) as usize];socket.read_exact(&mut bytes).unwrap();let request:serde_json::Value=serde_json::from_slice(&bytes).unwrap();assert_eq!(request["token"],"fixture-secret");assert_eq!(request["method"],"session/preferences/update");assert_eq!(request["params"]["knownRevision"],3);let reply=serde_json::to_vec(&json!({"result":{"defaultMode":"desktop","revision":4}})).unwrap();socket.write_all(&(reply.len() as u32).to_be_bytes()).unwrap();socket.write_all(&reply).unwrap();});
  let result=local_control(state.path(),"session/preferences/update",json!({"mode":"desktop","knownRevision":3,"commandId":"fixture-operation"})).unwrap();assert_eq!(result["revision"],4);worker.join().unwrap();
  assert!(local_control(state.path(),"turn/start",json!({})).is_err());
  // A team is spoken to from a phone: this window stops members and keeps the parts, and has no way to say anything to one.
  for refused in ["team/send","team/save","team/retry","team/reset"]{
   assert_eq!(local_control(state.path(),refused,json!({})).unwrap_err().to_string(),"Unsupported desktop control method","{refused}");
  }
  // What waits for a member and what was not started can be forgotten; a held ask is never started from here.
  for start in [json!({"roomId":"r","start":true}),json!({"roomId":"r"}),json!({"roomId":"r","start":"false"})]{
   assert_eq!(local_control(state.path(),"team/held",start).unwrap_err().to_string(),"Unsupported desktop control method");
  }
  // A member the lead proposed is turned down from here and never let in.
  for accept in [json!({"roomId":"r","id":"p-1","accept":true}),json!({"roomId":"r","id":"p-1"}),json!({"roomId":"r","id":"p-1","accept":"false"})]{
   assert_eq!(local_control(state.path(),"team/proposal",accept).unwrap_err().to_string(),"Unsupported desktop control method");
  }
  let listener=std::net::TcpListener::bind("127.0.0.1:0").unwrap();
  crate::storage::atomic(&state.path().join("control.json"),&json!({"protocol":1,"port":listener.local_addr().unwrap().port(),"token":"fixture-secret"})).unwrap();
  let worker=thread::spawn(move||for _ in 0..6{let(mut socket,_)=listener.accept().unwrap();let mut n=[0;4];socket.read_exact(&mut n).unwrap();let mut bytes=vec![0;u32::from_be_bytes(n) as usize];socket.read_exact(&mut bytes).unwrap();let request:serde_json::Value=serde_json::from_slice(&bytes).unwrap();let reply=serde_json::to_vec(&json!({"result":{"method":request["method"],"params":request["params"]}})).unwrap();socket.write_all(&(reply.len() as u32).to_be_bytes()).unwrap();socket.write_all(&reply).unwrap();});
  for(allowed,params) in [("team/models",json!({"roomId":"r","member":"前端","agent":"claude"})),("team/unqueue",json!({"roomId":"r","member":"前端","id":"a-1"})),("team/held",json!({"roomId":"r","start":false})),
   ("team/proposal",json!({"roomId":"r","id":"p-1","accept":false})),("agents/history/list",json!({"agent":"claude"})),("agents/history/import",json!({"agent":"claude","sessionId":"s-1","cwd":"D:/work"}))]{
   assert_eq!(local_control(state.path(),allowed,params.clone()).unwrap(),json!({"method":allowed,"params":params}));
  }
  worker.join().unwrap();
 }
}
