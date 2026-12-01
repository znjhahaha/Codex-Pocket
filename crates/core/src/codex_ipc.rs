//! Unix endpoint names observed in the official desktop bootstrap (module 92272).
//! Path selection is not authentication; callers must verify the connected peer.
use anyhow::{Result, ensure};
use sha2::{Digest, Sha256};

#[derive(Debug, PartialEq, Eq)]
pub struct Endpoint {
    pub path: String,
    pub alias_target: Option<String>,
    pub legacy: bool,
}

pub fn endpoints(home: &str, canonical_ipc: Option<&str>, temporary: &str, uid: u32, explicit: Option<&str>) -> Result<Vec<Endpoint>> {
    let absolute=|p:&str|p.starts_with('/') && !p.contains('\0');
    if let Some(path)=explicit {
        ensure!(absolute(path) && path.len()<=103,"macos_desktop_socket_invalid");
        return Ok(vec![Endpoint{path:path.into(),alias_target:None,legacy:false}]);
    }
    ensure!(absolute(home) && absolute(temporary),"macos_desktop_directory_invalid");
    let mut result=Vec::new();
    let direct=format!("{}/ipc/ipc.sock",home.trim_end_matches('/'));
    if direct.len()<=103 {
        result.push(Endpoint{path:direct,alias_target:None,legacy:false});
    } else if let Some(real)=canonical_ipc {
        ensure!(absolute(real),"macos_desktop_directory_invalid");
        let hash=format!("{:x}",Sha256::digest(real.as_bytes()));
        let path=format!("/tmp/codex-ipc-{uid}/{hash}/ipc.sock");
        ensure!(path.len()<=103,"macos_desktop_socket_invalid");
        result.push(Endpoint{path,alias_target:Some(real.into()),legacy:false});
    }
    let name=if uid==0 {"ipc.sock".into()}else{format!("ipc-{uid}.sock")};
    let legacy=format!("{}/codex-ipc/{name}",temporary.trim_end_matches('/'));
    if legacy.len()<=103 {result.push(Endpoint{path:legacy,alias_target:None,legacy:true});}
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn observed_current_and_legacy_locations_keep_home_precedence() {
        let paths=endpoints("/Users/me/.codex",None,"/private/var/tmp",501,None).unwrap();
        assert_eq!(paths[0],Endpoint{path:"/Users/me/.codex/ipc/ipc.sock".into(),alias_target:None,legacy:false});
        assert_eq!(paths[1].path,"/private/var/tmp/codex-ipc/ipc-501.sock");
        assert!(paths[1].legacy);
        assert_eq!(endpoints("/custom profile",None,"/tmp",0,None).unwrap()[1].path,"/tmp/codex-ipc/ipc.sock");
    }
    #[test]
    fn unix_limit_counts_utf8_bytes_and_long_alias_binds_realpath() {
        let home=format!("/{}","a".repeat(89)); // 90 + 13 = 103 bytes.
        assert_eq!(endpoints(&home,None,"/tmp",501,None).unwrap()[0].path,format!("{home}/ipc/ipc.sock"));
        let home=format!("/{}","界".repeat(31));
        let paths=endpoints(&home,Some("/physical/profile/ipc"),"/private/tmp",501,None).unwrap();
        // Digest computed independently with Node's createHash, as in the source.
        assert_eq!(paths[0].path,"/tmp/codex-ipc-501/5d3244a35de828d5e8d7ef05601d5a6051aa994efa34efa612bc4baf4b47a43e/ipc.sock");
        assert_eq!(paths[0].alias_target.as_deref(),Some("/physical/profile/ipc"));
        assert_eq!(endpoints(&home,None,"/tmp",501,None).unwrap().len(),1,"no fabricated alias without an existing canonical directory");
    }
    #[test]
    fn explicit_socket_is_exclusive_and_invalid_input_never_falls_back() {
        let paths=endpoints("/home",None,"/tmp",501,Some("/observed/socket")).unwrap();
        assert_eq!(paths.len(),1);assert_eq!(paths[0].path,"/observed/socket");
        for path in ["relative.sock","","/socket\0other"] {
            assert!(endpoints("/home",None,"/tmp",501,Some(path)).is_err());
        }
        assert!(endpoints("relative-home",None,"/tmp",501,None).is_err());
    }
}
