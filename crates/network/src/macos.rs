//! BSD address inventory, classified by public SystemConfiguration hardware metadata.
use super::*;
use std::{collections::HashMap, ffi::{c_void, CStr}, ptr};
type Ref = *const c_void;
const UTF8: u32 = 0x08000100;
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(value: Ref);
    fn CFArrayGetCount(array: Ref) -> isize;
    fn CFArrayGetValueAtIndex(array: Ref, index: isize) -> Ref;
    fn CFStringGetCString(string: Ref, buffer: *mut libc::c_char, size: isize, encoding: u32) -> u8;
    fn CFStringCreateWithCString(allocator: Ref, bytes: *const libc::c_char, encoding: u32) -> Ref;
    fn CFDictionaryGetValue(dictionary: Ref, key: Ref) -> Ref;
    fn CFGetTypeID(value: Ref) -> usize;
    fn CFStringGetTypeID() -> usize;
    fn CFDictionaryGetTypeID() -> usize;
}
#[link(name = "SystemConfiguration", kind = "framework")]
unsafe extern "C" {
    fn SCNetworkInterfaceCopyAll() -> Ref;
    fn SCNetworkInterfaceGetBSDName(interface: Ref) -> Ref;
    fn SCNetworkInterfaceGetInterfaceType(interface: Ref) -> Ref;
    fn SCNetworkInterfaceGetLocalizedDisplayName(interface: Ref) -> Ref;
    fn SCDynamicStoreCopyValue(store: Ref, key: Ref) -> Ref;
}
struct Owned(Ref);
impl Drop for Owned { fn drop(&mut self) { if !self.0.is_null() { unsafe { CFRelease(self.0) }; } } }
fn string(value: Ref) -> Option<String> {
    if value.is_null() || unsafe { CFGetTypeID(value) != CFStringGetTypeID() } { return None; }
    let mut bytes = [0i8; 1024];
    if unsafe { CFStringGetCString(value, bytes.as_mut_ptr(), bytes.len() as isize, UTF8) } == 0 { return None; }
    unsafe { CStr::from_ptr(bytes.as_ptr()) }.to_str().ok().map(str::to_owned)
}
fn key(bytes: &'static CStr) -> Owned { Owned(unsafe { CFStringCreateWithCString(ptr::null(), bytes.as_ptr(), UTF8) }) }
fn default_interface() -> Option<String> {
    let key = key(c"State:/Network/Global/IPv4");
    if key.0.is_null() { return None; }
    let dictionary = Owned(unsafe { SCDynamicStoreCopyValue(ptr::null(), key.0) });
    if dictionary.0.is_null() || unsafe { CFGetTypeID(dictionary.0) != CFDictionaryGetTypeID() } { return None; }
    let field = self::key(c"PrimaryInterface");
    if field.0.is_null() { return None; }
    string(unsafe { CFDictionaryGetValue(dictionary.0, field.0) })
}
pub fn interfaces() -> io::Result<Vec<Interface>> {
    let interfaces = Owned(unsafe { SCNetworkInterfaceCopyAll() });
    if interfaces.0.is_null() { return Err(io::Error::other("hardware_inventory_unavailable")); }
    let mut hardware = HashMap::new();
    let count = unsafe { CFArrayGetCount(interfaces.0) };
    if !(0..=4096).contains(&count) { return Err(io::Error::other("adapter_inventory_too_large")); }
    for index in 0..count {
        let interface = unsafe { CFArrayGetValueAtIndex(interfaces.0, index) };
        let Some(name) = string(unsafe { SCNetworkInterfaceGetBSDName(interface) }) else { continue };
        let kind = match string(unsafe { SCNetworkInterfaceGetInterfaceType(interface) }).as_deref() {
            Some("IEEE80211") => AdapterKind::Wifi,
            Some("Ethernet") => AdapterKind::Ethernet,
            Some("PPP" | "IPSec" | "6to4") => AdapterKind::Tunnel,
            Some("Bridge" | "Bond" | "VLAN") => AdapterKind::Virtual,
            _ => AdapterKind::Unknown,
        };
        let label = string(unsafe { SCNetworkInterfaceGetLocalizedDisplayName(interface) }).unwrap_or(name.clone());
        hardware.insert(name, (kind, label));
    }
    let default = default_interface();
    let mut first = ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut first) } != 0 { return Err(io::Error::last_os_error()); }
    struct Addresses(*mut libc::ifaddrs);
    impl Drop for Addresses { fn drop(&mut self) { unsafe { libc::freeifaddrs(self.0) }; } }
    let _addresses = Addresses(first);
    let mut rows = Vec::new();
    let mut current = first;
    while let Some(interface) = unsafe { current.as_ref() } {
        current = interface.ifa_next;
        if interface.ifa_addr.is_null() || interface.ifa_name.is_null()
            || interface.ifa_flags & libc::IFF_UP as u32 == 0 || interface.ifa_flags & libc::IFF_LOOPBACK as u32 != 0 { continue; }
        let address = unsafe { &*interface.ifa_addr };
        if i32::from(address.sa_family) != libc::AF_INET || usize::from(address.sa_len) < std::mem::size_of::<libc::sockaddr_in>() { continue; }
        let name = unsafe { CStr::from_ptr(interface.ifa_name) }.to_string_lossy().into_owned();
        let (kind, label) = hardware.get(&name).cloned().unwrap_or_else(|| (
            if interface.ifa_flags & libc::IFF_POINTOPOINT as u32 != 0 { AdapterKind::Tunnel } else { AdapterKind::Unknown }, name.clone()));
        let address = unsafe { &*interface.ifa_addr.cast::<libc::sockaddr_in>() };
        rows.push(Interface { name: label, address: Ipv4Addr::from(address.sin_addr.s_addr.to_ne_bytes()),
            interface_index: unsafe { libc::if_nametoindex(interface.ifa_name) }, kind, automatic: false,
            has_gateway: default.as_deref() == Some(&name), metric: 0 });
    }
    Ok(ranked(rows))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_inventory_has_real_indices_and_only_private_addresses() {
        for row in interfaces().unwrap() {
            assert!(row.interface_index > 0 && row.address.is_private());
            assert_eq!(row.automatic, matches!(row.kind, AdapterKind::Wifi | AdapterKind::Ethernet));
        }
    }
}
