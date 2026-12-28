//! Temporary WinINet bypasses. Never replace the user's list with a saved copy:
//! FlClash or the user may have edited it while the tunnel was running.
use huse_vpn_core::vpn_debug;
use std::io;
use std::ptr::{null, null_mut};
use windows_sys::core::w;
use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
use windows_sys::Win32::Networking::WinInet::{
    InternetSetOptionW, INTERNET_OPTION_REFRESH, INTERNET_OPTION_SETTINGS_CHANGED,
};
use windows_sys::Win32::System::Registry::{
    RegCloseKey, RegDeleteValueW, RegGetValueW, RegOpenKeyExW, RegSetValueExW, HKEY,
    HKEY_CURRENT_USER, KEY_QUERY_VALUE, KEY_SET_VALUE, REG_SZ, RRF_NOEXPAND, RRF_RT_REG_DWORD,
    RRF_RT_REG_SZ,
};

const BYPASSES: [&str; 2] = ["*.huse.cn", "222.243.204.22"];

struct Change {
    added: Vec<&'static str>,
    created: bool,
}

impl Change {
    fn plan(current: Option<&str>, enabled: bool) -> Option<(Self, String)> {
        if current.is_none() && !enabled {
            return None;
        }
        let list = current.unwrap_or_default();
        let added: Vec<_> = BYPASSES
            .into_iter()
            .filter(|item| !list.split(';').any(|s| s.trim().eq_ignore_ascii_case(item)))
            .collect();
        if added.is_empty() {
            return None;
        }
        let mut updated = list.to_owned();
        if !list.is_empty() && !list.ends_with(';') {
            updated.push(';');
        }
        updated.push_str(&added.join(";"));
        if list.ends_with(';') {
            updated.push(';');
        }
        Some((
            Self {
                added,
                created: current.is_none(),
            },
            updated,
        ))
    }

    fn undo(&self, current: &str) -> Option<String> {
        let mut entries: Vec<_> = current.split(';').collect();
        for item in &self.added {
            // Prefer our exact spelling, but tolerate proxy clients that have
            // reformatted the list. Remove at most one copy per insertion.
            let index = entries.iter().position(|s| s == item).or_else(|| {
                entries
                    .iter()
                    .position(|s| s.trim().eq_ignore_ascii_case(item))
            });
            if let Some(index) = index {
                entries.remove(index);
            }
        }
        let restored = entries.join(";");
        // An absent value and an existing empty REG_SZ are different states.
        if self.created && restored.is_empty() && !current.is_empty() {
            None
        } else {
            Some(restored)
        }
    }
}

pub(super) struct ProxyBypass(Change);

impl ProxyBypass {
    pub(super) fn apply() -> Option<Self> {
        Self::try_apply().unwrap_or_else(|_| {
            vpn_debug!("HUSE VPN: could not update proxy bypasses");
            None
        })
    }

    fn try_apply() -> io::Result<Option<Self>> {
        let key = InternetSettings::open()?;
        let current = key.list()?;
        let Some((change, updated)) = Change::plan(current.as_deref(), key.enabled()) else {
            return Ok(None);
        };
        key.write(Some(&updated))?;
        Ok(Some(Self(change)))
    }

    fn restore(&self) -> io::Result<()> {
        let key = InternetSettings::open()?;
        if let Some(current) = key.list()? {
            let restored = self.0.undo(&current);
            if restored.as_ref() != Some(&current) {
                key.write(restored.as_deref())?;
            }
        }
        Ok(())
    }
}

impl Drop for ProxyBypass {
    fn drop(&mut self) {
        if self.restore().is_err() {
            vpn_debug!("HUSE VPN: could not restore proxy bypasses");
        }
    }
}

// Only hold a key during a synchronous read/modify/write, never across await.
struct InternetSettings(HKEY);

fn check(status: u32) -> io::Result<()> {
    if status == ERROR_SUCCESS {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(status as i32))
    }
}

impl InternetSettings {
    fn open() -> io::Result<Self> {
        let mut key = null_mut();
        // SAFETY: the key path is NUL-terminated, and `key` receives the handle.
        check(unsafe {
            RegOpenKeyExW(
                HKEY_CURRENT_USER,
                w!(r"Software\Microsoft\Windows\CurrentVersion\Internet Settings"),
                0,
                KEY_QUERY_VALUE | KEY_SET_VALUE,
                &mut key,
            )
        })?;
        Ok(Self(key))
    }

    fn enabled(&self) -> bool {
        let mut value = 0u32;
        let mut size = size_of::<u32>() as u32;
        // SAFETY: the buffer is exactly one DWORD.
        let status = unsafe {
            RegGetValueW(
                self.0,
                null(),
                w!("ProxyEnable"),
                RRF_RT_REG_DWORD,
                null_mut(),
                (&mut value as *mut u32).cast(),
                &mut size,
            )
        };
        status == ERROR_SUCCESS && size == size_of::<u32>() as u32 && value == 1
    }

    fn list(&self) -> io::Result<Option<String>> {
        // SAFETY: first query the byte count, then pass the size of the live
        // UTF-16 buffer. A concurrent increase fails rather than truncating it.
        let read = |data, size: &mut u32| unsafe {
            RegGetValueW(
                self.0,
                null(),
                w!("ProxyOverride"),
                RRF_RT_REG_SZ | RRF_NOEXPAND,
                null_mut(),
                data,
                size,
            )
        };
        let mut bytes = 0;
        let status = read(null_mut(), &mut bytes);
        if status == ERROR_FILE_NOT_FOUND {
            return Ok(None);
        }
        check(status)?;
        bytes = bytes.checked_add(2).ok_or(io::ErrorKind::InvalidData)?;
        let mut data = vec![0u16; (bytes as usize).div_ceil(2)];
        check(read(data.as_mut_ptr().cast(), &mut bytes))?;
        data.truncate(bytes as usize / 2);
        if data.last() == Some(&0) {
            data.pop();
        }
        if bytes % 2 != 0 || data.contains(&0) {
            return Err(io::ErrorKind::InvalidData.into());
        }
        String::from_utf16(&data)
            .map(Some)
            .map_err(|_| io::ErrorKind::InvalidData.into())
    }

    fn write(&self, value: Option<&str>) -> io::Result<()> {
        if let Some(value) = value {
            let data: Vec<_> = value.encode_utf16().chain([0]).collect();
            let size = u32::try_from(size_of_val(data.as_slice()))
                .map_err(|_| io::ErrorKind::InvalidInput)?;
            // SAFETY: `data` includes the terminating NUL and lives through the call.
            check(unsafe {
                RegSetValueExW(
                    self.0,
                    w!("ProxyOverride"),
                    0,
                    REG_SZ,
                    data.as_ptr().cast(),
                    size,
                )
            })?;
        } else {
            // SAFETY: the key is open and the value name is NUL-terminated.
            check(unsafe { RegDeleteValueW(self.0, w!("ProxyOverride")) })?;
        }
        for option in [INTERNET_OPTION_SETTINGS_CHANGED, INTERNET_OPTION_REFRESH] {
            // SAFETY: these options take no buffer. Notification failure must
            // not discard ownership of a successful registry edit.
            if unsafe { InternetSetOptionW(null(), option, null(), 0) } == 0 {
                vpn_debug!("HUSE VPN: WinINet refresh failed for option {option}");
            }
        }
        Ok(())
    }
}

impl Drop for InternetSettings {
    fn drop(&mut self) {
        // SAFETY: `open` returned this handle and this is its only owner.
        unsafe { RegCloseKey(self.0) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn appends_only_missing_entries_without_reformatting_the_list() {
        let original = "localhost;127.*;10.*; *.HUSE.CN ;<local>";
        let (change, updated) = Change::plan(Some(original), false).unwrap();
        assert_eq!(updated, format!("{original};222.243.204.22"));
        assert_eq!(change.added, ["222.243.204.22"]);
        assert!(Change::plan(Some(&updated), true).is_none());
        assert_eq!(change.undo(&updated).as_deref(), Some(original));
    }

    #[test]
    fn existing_gateway_is_not_owned_by_the_tunnel() {
        let original = "<local>;222.243.204.22";
        let (change, updated) = Change::plan(Some(original), true).unwrap();
        assert_eq!(updated, "<local>;222.243.204.22;*.huse.cn");
        assert_eq!(change.undo(&updated).as_deref(), Some(original));
    }

    #[test]
    fn preserves_concurrent_edits_and_removes_only_one_copy_per_addition() {
        let (change, _) = Change::plan(Some("old;<local>"), true).unwrap();
        let edited = "new;<local>;*.huse.cn;222.243.204.22;intranet;*.huse.cn";
        assert_eq!(
            change.undo(edited).as_deref(),
            Some("new;<local>;intranet;*.huse.cn")
        );
        assert_eq!(change.undo("replaced").as_deref(), Some("replaced"));
        assert_eq!(
            change
                .undo(" *.HUSE.CN ;<local>; 222.243.204.22 ")
                .as_deref(),
            Some("<local>")
        );
    }

    #[test]
    fn empty_and_local_lists_round_trip_with_their_delimiters() {
        for original in ["", "<local>", "<local>;", "主机;;localhost;<local>;"] {
            let (change, updated) = Change::plan(Some(original), false).unwrap();
            assert!(updated.starts_with(original));
            assert!(updated.contains("*.huse.cn;222.243.204.22"));
            assert_eq!(change.undo(&updated).as_deref(), Some(original));
        }
    }

    #[test]
    fn absent_override_is_created_only_for_an_enabled_proxy() {
        assert!(Change::plan(None, false).is_none());
        let (change, updated) = Change::plan(None, true).unwrap();
        assert_eq!(updated, "*.huse.cn;222.243.204.22");
        assert_eq!(change.undo(&updated), None);
        assert_eq!(
            change.undo(&format!("{updated};other")).as_deref(),
            Some("other")
        );
    }
}
