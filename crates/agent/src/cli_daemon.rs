//! Starting the shared Codex CLI daemon from Pocket's background.

/// `codex app-server daemon start` leaves a server running after it has exited. On Windows it
/// refuses to when the job it runs in would end that server with it ("this Windows launcher
/// prevents background processes from outliving it"), and Pocket's background is always in
/// such a job: an installer starts it, or the task scheduler does. Every start then failed at
/// once, and a conversation waiting to be recovered on the CLI waited for good.
///
/// A job of our own that allows leaving it, nested inside the one we were given, is what the
/// npm launcher gives the same command and all the daemon asks for. It limits nothing and ends
/// nothing: the outer jobs keep whatever hold they had.
#[cfg(windows)]
pub(crate) fn allow_outliving() {
    use windows_sys::Win32::System::{JobObjects::*, Threading::GetCurrentProcess};
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if job.is_null() {
            return;
        }
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_BREAKAWAY_OK;
        if SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info as *const _ as _,
            std::mem::size_of_val(&info) as u32) != 0
        {
            AssignProcessToJobObject(job, GetCurrentProcess());
        }
        // Kept for the life of the process: the job has no kill-on-close, so closing the
        // handle would change nothing, and keeping it costs one handle.
    });
}

#[cfg(not(windows))]
pub(crate) fn allow_outliving() {}

#[cfg(all(test, windows))]
mod tests {
    #[test]
    fn a_child_may_leave_our_job_whatever_job_we_were_started_in() {
        use std::os::windows::process::CommandExt;
        super::allow_outliving();
        super::allow_outliving();
        // CREATE_BREAKAWAY_FROM_JOB is what the daemon asks for; it is refused with
        // "access denied" where the innermost job does not allow it.
        let status = std::process::Command::new("cmd.exe").args(["/c", "exit", "0"])
            .creation_flags(0x0100_0000 | 0x0800_0000).status();
        assert!(matches!(&status, Ok(s) if s.success()), "a child could not leave the job: {status:?}");
    }
}
