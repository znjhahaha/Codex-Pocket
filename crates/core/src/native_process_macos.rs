//! Darwin process identities come from libproc, never `ps` or a saved PID.
use super::NativeProcess;
use std::io;

fn birth(pid: u32, seconds: u64, micros: u64) -> io::Result<NativeProcess> {
    if pid == 0 || pid > i32::MAX as u32 || seconds == 0 || micros >= 1_000_000 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let created_at = seconds.checked_mul(1_000_000).and_then(|s| s.checked_add(micros))
        .ok_or(io::ErrorKind::InvalidData)?;
    Ok(NativeProcess { pid, created_at })
}

#[cfg(target_os = "macos")]
fn bsd(pid: u32) -> io::Result<libc::proc_bsdinfo> {
    if pid == 0 || pid > i32::MAX as u32 { return Err(io::ErrorKind::InvalidInput.into()); }
    let mut info: libc::proc_bsdinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of_val(&info) as i32;
    let read = unsafe { libc::proc_pidinfo(pid as i32, libc::PROC_PIDTBSDINFO, 0, (&mut info as *mut libc::proc_bsdinfo).cast(), size) };
    if read <= 0 { return Err(io::Error::last_os_error()); }
    if read != size || info.pbi_pid != pid { return Err(io::ErrorKind::InvalidData.into()); }
    Ok(info)
}

#[cfg(target_os = "macos")]
pub fn capture(pid: u32) -> io::Result<NativeProcess> {
    let info = bsd(pid)?;
    birth(pid, info.pbi_start_tvsec, info.pbi_start_tvusec)
}

#[cfg(target_os = "macos")]
pub fn terminated(expected: &NativeProcess) -> bool {
    match bsd(expected.pid) {
        Ok(info) => info.pbi_status == 5 /* SZOMB */ || birth(expected.pid, info.pbi_start_tvsec, info.pbi_start_tvusec).is_ok_and(|p| p != *expected),
        // EPERM, short results and other query failures do not release ownership.
        Err(e) => e.raw_os_error() == Some(libc::ESRCH),
    }
}

/// Current-user executable identity, read on both sides of the image query.
#[cfg(target_os = "macos")]
pub fn inspect(pid: u32) -> io::Result<(NativeProcess, std::path::PathBuf)> {
    use std::{ffi::OsString, os::unix::ffi::OsStringExt};
    let info = bsd(pid)?;
    let uid = unsafe { libc::geteuid() };
    if info.pbi_uid != uid || info.pbi_ruid != uid || info.pbi_status == 5 {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let identity = birth(pid, info.pbi_start_tvsec, info.pbi_start_tvusec)?;
    let mut bytes = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    let count = unsafe { libc::proc_pidpath(pid as i32, bytes.as_mut_ptr().cast(), bytes.len() as u32) };
    if count <= 0 { return Err(io::Error::last_os_error()); }
    if count as usize >= bytes.len() { return Err(io::ErrorKind::InvalidData.into()); }
    bytes.truncate(count as usize);
    let path = std::path::PathBuf::from(OsString::from_vec(bytes));
    let after = bsd(pid)?;
    if !path.is_absolute() || after.pbi_uid != uid || after.pbi_ruid != uid || after.pbi_status == 5
        || birth(pid, after.pbi_start_tvsec, after.pbi_start_tvusec)? != identity {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    Ok((identity, path))
}

/// Authenticate a connected AF_UNIX socket before sending any protocol bytes.
#[cfg(target_os = "macos")]
pub fn socket_peer(socket: std::os::fd::BorrowedFd<'_>) -> io::Result<NativeProcess> {
    use std::os::fd::AsRawFd;
    let (mut uid, mut gid) = (0, 0);
    if unsafe { libc::getpeereid(socket.as_raw_fd(), &mut uid, &mut gid) } != 0 { return Err(io::Error::last_os_error()); }
    if uid != unsafe { libc::geteuid() } { return Err(io::ErrorKind::PermissionDenied.into()); }
    let mut pid: libc::pid_t = 0;
    let mut size = std::mem::size_of_val(&pid) as libc::socklen_t;
    if unsafe { libc::getsockopt(socket.as_raw_fd(), libc::SOL_LOCAL, libc::LOCAL_PEERPID,
        (&mut pid as *mut libc::pid_t).cast(), &mut size) } != 0 { return Err(io::Error::last_os_error()); }
    if size as usize != std::mem::size_of_val(&pid) || pid <= 0 { return Err(io::ErrorKind::PermissionDenied.into()); }
    inspect(pid as u32).map(|v| v.0)
}

/// Session-scoped open-file owners. The selected inode is pinned during the
/// inventory. A denied process/FD query is uncertainty, never an empty inventory.
#[cfg(target_os = "macos")]
pub fn file_holders(path: &std::path::Path) -> io::Result<Vec<NativeProcess>> {
    use std::os::unix::fs::MetadataExt;
    #[repr(C)]
    struct FileInfo { flags:u32, status:u32, offset:i64, kind:i32, guards:u32 }
    #[repr(C)]
    struct VnodeFd { file:FileInfo, vnode:libc::vnode_info }
    let selected=std::fs::File::open(path)?;
    let metadata=selected.metadata()?;
    if !metadata.is_file(){return Err(io::ErrorKind::InvalidInput.into())}
    // PROC_UID_ONLY from Apple's proc_info.h. Extra space detects growth rather
    // than accepting a truncated list as release evidence.
    let uid=unsafe{libc::geteuid()};
    let mut pids=vec![0i32; 65536];
    let capacity=(pids.len()*std::mem::size_of::<i32>()) as i32;
    let bytes=unsafe{libc::proc_listpids(4,uid,pids.as_mut_ptr().cast(),capacity)};
    if bytes<=0{return Err(io::Error::last_os_error())}
    if bytes>=capacity||bytes%4!=0{return Err(io::ErrorKind::InvalidData.into())}
    pids.truncate(bytes as usize/4);
    let mut owners=Vec::new();
    for pid in pids.into_iter().filter(|p|*p>0) {
        let before=match capture(pid as u32){Ok(p)=>p,Err(e) if e.raw_os_error()==Some(libc::ESRCH)=>continue,Err(e)=>return Err(e)};
        let mut fds:Vec<libc::proc_fdinfo>=(0..65536).map(|_|unsafe{std::mem::zeroed()}).collect();
        let capacity=(fds.len()*std::mem::size_of::<libc::proc_fdinfo>()) as i32;
        let bytes=unsafe{libc::proc_pidinfo(pid,libc::PROC_PIDLISTFDS,0,fds.as_mut_ptr().cast(),capacity)};
        if bytes<=0 {
            if before.terminated(){continue}
            return Err(io::Error::last_os_error())
        }
        if bytes>=capacity||bytes as usize%std::mem::size_of::<libc::proc_fdinfo>()!=0{return Err(io::ErrorKind::InvalidData.into())}
        fds.truncate(bytes as usize/std::mem::size_of::<libc::proc_fdinfo>());
        let mut holds=false;
        for fd in fds.into_iter().filter(|f|f.proc_fdtype==libc::PROX_FDTYPE_VNODE as u32) {
            let mut info:VnodeFd=unsafe{std::mem::zeroed()};
            let size=std::mem::size_of_val(&info) as i32;
            let bytes=unsafe{libc::proc_pidfdinfo(pid,fd.proc_fd,1,(&mut info as *mut VnodeFd).cast(),size)};
            if bytes<=0 {
                let error=io::Error::last_os_error();
                if error.raw_os_error()==Some(libc::EBADF)||before.terminated(){continue}
                return Err(error)
            }
            if bytes!=size{return Err(io::ErrorKind::InvalidData.into())}
            if u64::from(info.vnode.vi_stat.vst_dev)==metadata.dev()&&info.vnode.vi_stat.vst_ino==metadata.ino(){holds=true;break}
        }
        if holds {
            if before.terminated(){continue}
            if capture(pid as u32)?!=before{return Err(io::ErrorKind::WouldBlock.into())}
            owners.push(before);
        }
    }
    let after=std::fs::metadata(path)?;
    if metadata.dev()!=after.dev()||metadata.ino()!=after.ino(){return Err(io::ErrorKind::WouldBlock.into())}
    Ok(owners)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn birth_retains_microseconds_and_rejects_invalid_kernel_values() {
        assert_ne!(birth(7, 100, 1).unwrap(), birth(7, 100, 2).unwrap());
        assert_eq!(birth(7, 100, 1).unwrap().created_at, 100_000_001);
        for (pid, sec, us) in [(0, 1, 0), (u32::MAX, 1, 0), (1, 0, 0), (1, 1, 1_000_000), (1, u64::MAX, 0)] {
            assert!(birth(pid, sec, us).is_err());
        }
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn live_image_pid_reuse_and_child_exit() {
        let (me, image) = inspect(std::process::id()).unwrap();
        assert!(image.is_file()); assert!(!me.terminated());
        assert!(NativeProcess { created_at: me.created_at - 1, ..me }.terminated());
        let mut child = std::process::Command::new("/bin/sleep").arg("30").spawn().unwrap();
        let identity = capture(child.id()).unwrap();
        assert!(!identity.terminated());
        child.kill().unwrap(); child.wait().unwrap();
        assert!(identity.terminated());
        assert!(!NativeProcess { pid: 0, created_at: 1 }.terminated());
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn socket_kernel_peer_matches_process_before_protocol() {
        use std::os::fd::AsFd;
        let (a, _b) = std::os::unix::net::UnixStream::pair().unwrap();
        assert_eq!(socket_peer(a.as_fd()).unwrap(), capture(std::process::id()).unwrap());
        let file = std::fs::File::open("/dev/null").unwrap();
        assert!(socket_peer(file.as_fd()).is_err());
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn open_inode_inventory_includes_our_live_handle() {
        let directory=tempfile::tempdir().unwrap();
        let path=directory.path().join("rollout");
        let _handle=std::fs::File::create(&path).unwrap();
        // Sandboxed CI can deny other same-user process inspection. Such a
        // denial must remain an error; installed acceptance must obtain a list.
        match file_holders(&path) {
            Ok(owners)=>assert!(owners.contains(&capture(std::process::id()).unwrap())),
            Err(e)=>assert!(matches!(e.raw_os_error(),Some(libc::EPERM|libc::EACCES))),
        }
        assert!(file_holders(&directory.path().join("missing")).is_err());
    }
}
