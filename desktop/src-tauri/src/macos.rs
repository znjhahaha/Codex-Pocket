use std::sync::atomic::{AtomicBool, Ordering};
unsafe extern "C" {
    fn pocket_sparkle_start() -> i32;
    fn pocket_sparkle_check() -> i32;
    fn pocket_sparkle_automatic(enabled:i32) -> i32;
    fn pocket_sparkle_enabled() -> i32;
}
static AVAILABLE:AtomicBool=AtomicBool::new(false);
static AUTOMATIC:AtomicBool=AtomicBool::new(false);
pub fn start_updater(){
    AVAILABLE.store(unsafe{pocket_sparkle_start()}==0,Ordering::Release);
    AUTOMATIC.store(unsafe{pocket_sparkle_enabled()}!=0,Ordering::Release);
}
pub fn check_updates()->bool {unsafe{pocket_sparkle_check()==0}}
pub fn automatic_updates(enabled:bool)->bool {
    if unsafe{pocket_sparkle_automatic(i32::from(enabled))}!=0{return false}
    AUTOMATIC.store(unsafe{pocket_sparkle_enabled()}!=0,Ordering::Release);true
}
pub fn status()->(bool,bool){(AVAILABLE.load(Ordering::Acquire),AUTOMATIC.load(Ordering::Acquire))}
