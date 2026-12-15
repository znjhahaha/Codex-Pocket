//! Keeping the computer awake while Codex works.
//!
//! Windows ties the request to the thread that makes it and drops it when that thread ends, so it is made from the
//! tray's own loop, which lives as long as the tray does. Only sleep is held off: the display may still turn off.
use serde_json::Value;

/// Awake is asked for only on evidence: the setting is on and a fresh reading of the helper counts a turn in
/// progress, either verified across every runtime (`activeTurns`) or seen in the runtimes that answered
/// (`observedTurns`). A reading that saw nothing running asks for nothing.
pub fn wanted(enabled:bool,activity:&Value)->bool{
    enabled&&running(activity)>0
}
/// The turns known to be in progress: the verified count, or failing that what was seen.
pub fn running(activity:&Value)->u64{
    activity["activeTurns"].as_u64().or(activity["observedTurns"].as_u64()).unwrap_or(0)
}

#[cfg(windows)]
mod system {
    const ES_CONTINUOUS:u32=0x8000_0000;
    const ES_SYSTEM_REQUIRED:u32=0x0000_0001;
    #[link(name="kernel32")]
    extern "system" { fn SetThreadExecutionState(flags:u32)->u32; }
    /// False when Windows refused the request.
    pub fn hold(awake:bool)->bool{
        // SAFETY: the call takes a plain flag word and changes only this thread's power request.
        unsafe{SetThreadExecutionState(if awake{ES_CONTINUOUS|ES_SYSTEM_REQUIRED}else{ES_CONTINUOUS})!=0}
    }
}
#[cfg(not(windows))]
mod system { pub fn hold(_:bool)->bool{false} }

pub const SUPPORTED:bool=cfg!(windows);
/// Ask for the computer to stay awake, or give the request back. Call it from one long-lived thread.
pub fn hold(awake:bool)->bool{system::hold(awake)}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn awake_needs_the_setting_and_a_verified_turn_in_progress(){
        assert!(wanted(true,&json!({"activeTurns":2})));
        assert!(!wanted(false,&json!({"activeTurns":2})));
        assert!(!wanted(true,&json!({"activeTurns":0})));
        // The helper says null when it could not verify what is running: that is not evidence of work.
        assert!(!wanted(true,&json!({"activeTurns":null})));
        // Where not every runtime could be verified, a turn seen running is still a turn running.
        assert!(wanted(true,&json!({"activeTurns":null,"observedTurns":1})));
        assert!(!wanted(true,&json!({"activeTurns":null,"observedTurns":0})));
        assert_eq!(running(&json!({"activeTurns":2,"observedTurns":5})),2);
        assert!(!wanted(true,&Value::Null));
    }
    #[cfg(windows)]
    #[test]
    fn the_request_is_taken_and_given_back(){
        assert!(hold(true));
        assert!(hold(false));
    }
}
