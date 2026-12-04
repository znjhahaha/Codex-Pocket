//! File creation with the process user as owner, including under elevation.
//! Access rules still come from the parent directory; no privileges are enabled.
use std::{
    fs::File,
    io,
    os::windows::{
        ffi::OsStrExt,
        io::{FromRawHandle, OwnedHandle},
    },
    path::Path,
    ptr::null_mut,
};
use windows_sys::Win32::{
    Foundation::{ERROR_INSUFFICIENT_BUFFER, GENERIC_READ, GENERIC_WRITE, INVALID_HANDLE_VALUE},
    Security::{
        GetTokenInformation, InitializeSecurityDescriptor, SetSecurityDescriptorOwner, TokenUser,
        PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES, SECURITY_DESCRIPTOR, TOKEN_QUERY, TOKEN_USER,
    },
    Storage::FileSystem::{
        CreateFileW, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, FILE_ATTRIBUTE_TEMPORARY,
        FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
    },
    System::Threading::{GetCurrentProcess, OpenProcessToken},
};

/// Creates a new read/write file without replacing an existing object. Deletion
/// is not shared, so callers may hold a stable lock file with this handle.
pub fn create_new(path: &Path) -> io::Result<File> {
    with_owner(|descriptor| create(path, descriptor, FILE_ATTRIBUTE_NORMAL, false))
}

/// Creates staging storage whose owner survives atomic publication. Its share
/// flags allow rename while existing readers retain their previous snapshots.
pub fn staging_file(parent: &Path) -> io::Result<tempfile::NamedTempFile> {
    with_owner(|descriptor| {
        tempfile::Builder::new().make_in(parent, |path| {
            create(path, descriptor, FILE_ATTRIBUTE_TEMPORARY, true)
        })
    })
}

fn with_owner<T>(create: impl FnOnce(PSECURITY_DESCRIPTOR) -> io::Result<T>) -> io::Result<T> {
    unsafe {
        let mut token = null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return Err(io::Error::last_os_error());
        }
        let _token = OwnedHandle::from_raw_handle(token);
        let mut size = 0;
        if GetTokenInformation(token, TokenUser, null_mut(), 0, &mut size) == 0 {
            let error = io::Error::last_os_error();
            if error.raw_os_error() != Some(ERROR_INSUFFICIENT_BUFFER as i32) {
                return Err(error);
            }
        }
        if (size as usize) < std::mem::size_of::<TOKEN_USER>() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "Missing Windows process user",
            ));
        }
        let mut user = vec![0usize; (size as usize).div_ceil(std::mem::size_of::<usize>())];
        if GetTokenInformation(token, TokenUser, user.as_mut_ptr().cast(), size, &mut size) == 0 {
            return Err(io::Error::last_os_error());
        }
        let mut descriptor: SECURITY_DESCRIPTOR = std::mem::zeroed();
        let security = (&mut descriptor as *mut SECURITY_DESCRIPTOR).cast();
        if InitializeSecurityDescriptor(security, 1) == 0
            || SetSecurityDescriptorOwner(
                security,
                (*user.as_ptr().cast::<TOKEN_USER>()).User.Sid,
                0,
            ) == 0
        {
            return Err(io::Error::last_os_error());
        }
        // The absolute descriptor points into `user`, which remains alive
        // throughout creation. An absent DACL preserves normal inheritance.
        create(security)
    }
}

fn create(
    path: &Path,
    descriptor: PSECURITY_DESCRIPTOR,
    flags: u32,
    share_delete: bool,
) -> io::Result<File> {
    let mut name: Vec<u16> = path.as_os_str().encode_wide().collect();
    if name.contains(&0) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "File path contains a null character",
        ));
    }
    name.push(0);
    let attributes = SECURITY_ATTRIBUTES {
        nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor,
        bInheritHandle: 0,
    };
    let sharing =
        FILE_SHARE_READ | FILE_SHARE_WRITE | if share_delete { FILE_SHARE_DELETE } else { 0 };
    let handle = unsafe {
        CreateFileW(
            name.as_ptr(),
            GENERIC_READ | GENERIC_WRITE,
            sharing,
            &attributes,
            CREATE_NEW,
            flags,
            null_mut(),
        )
    };
    if handle == INVALID_HANDLE_VALUE {
        return Err(io::Error::last_os_error());
    }
    Ok(unsafe { File::from_raw_handle(handle) })
}
