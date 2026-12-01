//! Keep Windows entry-point names at existing call sites; map the native payload once.
pub fn file(name: &str) -> &str {
    if cfg!(target_os = "macos") { name.strip_suffix(".exe").unwrap_or(name) } else { name }
}
pub const MANIFEST: &str = if cfg!(target_os = "macos") { "runtime-manifest.json" } else { "windows-manifest.json" };
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn platform_names_keep_scripts_and_native_entrypoints_distinct() {
        assert_eq!(file("pocket-agent.exe"), if cfg!(target_os = "macos") {"pocket-agent"} else {"pocket-agent.exe"});
        assert_eq!(file("windows-startup.ps1"), "windows-startup.ps1");
        assert_eq!(file("datachannel.dylib"), "datachannel.dylib");
    }
}
