//! Decisions shared by macOS installation and platform-independent regression tests.
use anyhow::{Result, ensure};
use serde_json::Value;

pub fn stage_allowed(existing:&Value,from:&str,to:&str)->Result<bool>{
    if existing.is_null(){return Ok(true)}
    ensure!(existing["schema"]==1,"macos_update_journal_invalid");
    if existing["from"]==from && existing["to"]==to {return Ok(false)}
    ensure!(matches!(existing["phase"].as_str(),Some("succeeded"|"rolled_back")),"macos_previous_update_unresolved");
    Ok(true)
}

pub fn validate_previous(record:&Value,root:&std::path::Path,state:&std::path::Path,from:&str)->Result<()>{
    ensure!(record["version"]==3 && record["installRoot"].as_str().map(std::path::Path::new)==Some(root)
        && record["stateDirectory"].as_str().map(std::path::Path::new)==Some(state)
        && record["generation"]==from && record["releaseHash"]==from
        && record["bridge"].as_str().map(std::path::Path::new)==Some(root.join("pocket-launcher").as_path()),"macos_previous_pointer_invalid");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn a_new_release_never_overwrites_an_unresolved_handoff(){
        for phase in ["staged","switching","failed"] {
            let record=json!({"schema":1,"phase":phase,"from":"old","to":"current"});
            assert!(!stage_allowed(&record,"old","current").unwrap());
            assert!(stage_allowed(&record,"current","next").is_err());
        }
        for phase in ["succeeded","rolled_back"] {
            assert!(stage_allowed(&json!({"schema":1,"phase":phase,"from":"old","to":"current"}),"current","next").unwrap());
        }
        assert!(stage_allowed(&Value::Null,"a","b").unwrap());
    }
    #[test]
    fn rollback_pointer_cannot_change_state_or_cross_installations(){
        let directory=crate::test_support::tempdir();let root=directory.path();let state=root.join("agent");let generation="a".repeat(64);
        let record=json!({"version":3,"installRoot":root,"stateDirectory":state,"bridge":root.join("pocket-launcher"),"generation":generation,"releaseHash":generation});
        validate_previous(&record,root,&state,&generation).unwrap();
        for field in ["installRoot","stateDirectory","bridge","generation","releaseHash"] {
            let mut bad=record.clone();bad[field]=json!("other");assert!(validate_previous(&bad,root,&state,&generation).is_err());
        }
    }
}
