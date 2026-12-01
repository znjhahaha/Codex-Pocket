//! Apple mobile builds link the audited adapter into the application binary.
//! There is no downloaded library or run-time library search on iOS.
use super::{Callback, c_char, c_void};
pub fn available() -> bool {
    true
}
unsafe extern "C" {
    pub fn p2p_create_config(
        g: u64,
        b: *const c_char,
        s: *const c_char,
        c: Callback,
        u: *mut c_void,
    ) -> u64;
    pub fn p2p_start(h: u64, g: u64, o: i32) -> i32;
    pub fn p2p_remote_description(h: u64, g: u64, s: *const c_char, k: *const c_char) -> i32;
    pub fn p2p_remote_candidate(h: u64, g: u64, c: *const c_char, m: *const c_char) -> i32;
    pub fn p2p_read(h: u64, b: *mut u8, n: i32) -> i32;
    pub fn p2p_write(h: u64, b: *const u8, n: i32) -> i32;
    pub fn p2p_flush(h: u64) -> i32;
    pub fn p2p_close(h: u64, g: i32) -> i32;
    pub fn p2p_status(h: u64) -> i32;
    pub fn p2p_destroy(h: u64);
}
