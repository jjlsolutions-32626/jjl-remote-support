//! Managed installs: PCs that JJL Computer Solutions looks after.
//!
//! JJL's private installer writes the admin password to a registry key that only
//! SYSTEM and administrators can read. This repository and its builds are public,
//! so the password must never be compiled in. Without the "Managed" value the app
//! behaves like a normal install.

#[cfg(windows)]
const KEY: &str = r"SOFTWARE\JJL\RemoteSupport";
#[cfg(windows)]
const SECRET_KEY: &str = r"SOFTWARE\JJL\RemoteSupport\Secret";

/// Passed to the main window to open the support tab. The app's own link prefix
/// contains spaces, so it can't be parsed as a link.
pub const SUPPORT_LINK: &str = "jjl-support://open";

lazy_static::lazy_static! {
    static ref MANAGED: bool = read_managed();
}

pub fn is_managed() -> bool {
    *MANAGED
}

#[cfg(windows)]
fn open(path: &str) -> std::io::Result<winreg::RegKey> {
    use winreg::enums::*;
    winreg::RegKey::predef(HKEY_LOCAL_MACHINE)
        .open_subkey_with_flags(path, KEY_READ | KEY_WOW64_64KEY)
}

#[cfg(windows)]
fn read_managed() -> bool {
    open(KEY)
        .and_then(|k| k.get_value::<u32, _>("Managed"))
        .map_or(false, |v| v == 1)
}

#[cfg(not(windows))]
fn read_managed() -> bool {
    false
}

/// Read on every login so a password pushed by JJL works without a restart.
/// Only the service process has the rights to read it.
#[cfg(windows)]
pub fn admin_password() -> Option<String> {
    match open(SECRET_KEY).and_then(|k| k.get_value::<String, _>("Password")) {
        Ok(p) if !p.is_empty() => Some(p),
        Ok(_) => None,
        Err(e) => {
            hbb_common::log::error!("Managed install, but the admin password is unreadable: {}", e);
            None
        }
    }
}

#[cfg(not(windows))]
pub fn admin_password() -> Option<String> {
    None
}

/// Admin password only, no one-time codes, and no settings that could turn it off.
pub fn apply_managed_settings() {
    if !is_managed() {
        return;
    }
    use hbb_common::config::{BUILTIN_SETTINGS, OVERWRITE_SETTINGS};
    let mut overwrite = OVERWRITE_SETTINGS.write().unwrap();
    for (k, v) in [
        ("verification-method", "use-permanent-password"),
        ("approve-mode", "password"),
        ("stop-service", "N"),
    ] {
        overwrite.insert(k.to_owned(), v.to_owned());
    }
    let mut builtin = BUILTIN_SETTINGS.write().unwrap();
    for k in [
        "jjl-managed",
        "disable-change-permanent-password",
        "disable-change-id",
        "hide-security-settings",
        "hide-network-settings",
        "remove-preset-password-warning",
    ] {
        builtin.insert(k.to_owned(), "Y".to_owned());
    }
}
