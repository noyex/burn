//! Storage for the CLIProxyAPI management key: Windows Credential Manager in the app, memory in
//! tests. The key is never written to settings, logs or files.

use super::endpoint::Endpoint;
use super::model::CliProxyError;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub trait SecretStore: Send + Sync {
    fn management_key(&self, endpoint: &Endpoint) -> Result<Option<String>, CliProxyError>;
    fn set_management_key(&self, key: &str, endpoint: &Endpoint) -> Result<(), CliProxyError>;
    fn remove_management_key(&self, endpoint: &Endpoint) -> Result<(), CliProxyError>;
}

impl<T: SecretStore + ?Sized> SecretStore for Arc<T> {
    fn management_key(&self, endpoint: &Endpoint) -> Result<Option<String>, CliProxyError> {
        (**self).management_key(endpoint)
    }

    fn set_management_key(&self, key: &str, endpoint: &Endpoint) -> Result<(), CliProxyError> {
        (**self).set_management_key(key, endpoint)
    }

    fn remove_management_key(&self, endpoint: &Endpoint) -> Result<(), CliProxyError> {
        (**self).remove_management_key(endpoint)
    }
}

/// Trims the key and rejects values that could not be a key or could break the header.
pub fn validate_key(raw: &str) -> Result<String, CliProxyError> {
    let key = raw.trim();
    if key.is_empty() || key.len() > 1024 || key.chars().any(char::is_control) {
        return Err(CliProxyError::InvalidKey);
    }
    Ok(key.to_string())
}

/// In-process store for tests and previews.
#[derive(Default)]
pub struct MemorySecretStore {
    keys: Mutex<HashMap<Endpoint, String>>,
}

impl MemorySecretStore {
    pub fn with_key(key: &str, endpoint: Endpoint) -> Self {
        let store = MemorySecretStore::default();
        store.keys.lock().unwrap().insert(endpoint, key.to_string());
        store
    }
}

impl SecretStore for MemorySecretStore {
    fn management_key(&self, endpoint: &Endpoint) -> Result<Option<String>, CliProxyError> {
        Ok(self.keys.lock().unwrap().get(endpoint).cloned())
    }

    fn set_management_key(&self, key: &str, endpoint: &Endpoint) -> Result<(), CliProxyError> {
        let key = validate_key(key)?;
        self.keys.lock().unwrap().insert(*endpoint, key);
        Ok(())
    }

    fn remove_management_key(&self, endpoint: &Endpoint) -> Result<(), CliProxyError> {
        self.keys.lock().unwrap().remove(endpoint);
        Ok(())
    }
}

/// Windows Credential Manager, generic credential per endpoint, persisted for this user on this
/// machine only (never roams).
#[cfg(windows)]
pub struct CredentialManagerStore;

#[cfg(windows)]
mod credman {
    use super::*;
    use windows::Win32::Foundation::ERROR_NOT_FOUND;
    use windows::Win32::Security::Credentials::{
        CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW, CredWriteW,
    };
    use windows::core::{PCWSTR, PWSTR};

    fn target(endpoint: &Endpoint) -> Vec<u16> {
        format!("Burn/CLIProxyAPI/{}", endpoint.secret_account()).encode_utf16().chain([0]).collect()
    }

    fn not_found(e: &windows::core::Error) -> bool {
        e.code() == ERROR_NOT_FOUND.to_hresult()
    }

    fn failed(e: windows::core::Error) -> CliProxyError {
        CliProxyError::SecretStore(format!("{:#x}", e.code().0))
    }

    impl SecretStore for CredentialManagerStore {
        fn management_key(&self, endpoint: &Endpoint) -> Result<Option<String>, CliProxyError> {
            let name = target(endpoint);
            let mut cred: *mut CREDENTIALW = std::ptr::null_mut();
            // SAFETY: `name` is NUL-terminated and outlives the call; `cred` is freed below.
            match unsafe { CredReadW(PCWSTR(name.as_ptr()), CRED_TYPE_GENERIC, None, &mut cred) } {
                Ok(()) => {}
                Err(e) if not_found(&e) => return Ok(None),
                Err(e) => return Err(failed(e)),
            }
            // SAFETY: CredReadW succeeded, so `cred` points to a valid CREDENTIALW whose blob holds
            // `CredentialBlobSize` bytes until CredFree.
            let bytes = unsafe {
                let c = &*cred;
                let blob = if c.CredentialBlob.is_null() {
                    Vec::new()
                } else {
                    std::slice::from_raw_parts(c.CredentialBlob, c.CredentialBlobSize as usize).to_vec()
                };
                CredFree(cred as *const _);
                blob
            };
            Ok(String::from_utf8(bytes).ok())
        }

        fn set_management_key(&self, key: &str, endpoint: &Endpoint) -> Result<(), CliProxyError> {
            let key = validate_key(key)?;
            let mut name = target(endpoint);
            let mut user: Vec<u16> = "Burn".encode_utf16().chain([0]).collect();
            let mut blob = key.into_bytes();
            let cred = CREDENTIALW {
                Type: CRED_TYPE_GENERIC,
                TargetName: PWSTR(name.as_mut_ptr()),
                CredentialBlobSize: blob.len() as u32,
                CredentialBlob: blob.as_mut_ptr(),
                Persist: CRED_PERSIST_LOCAL_MACHINE,
                UserName: PWSTR(user.as_mut_ptr()),
                ..Default::default()
            };
            // SAFETY: every pointer in `cred` refers to a live local buffer for the whole call.
            let result = unsafe { CredWriteW(&cred, 0) };
            blob.fill(0);
            result.map_err(failed)
        }

        fn remove_management_key(&self, endpoint: &Endpoint) -> Result<(), CliProxyError> {
            let name = target(endpoint);
            // SAFETY: `name` is NUL-terminated and outlives the call.
            match unsafe { CredDeleteW(PCWSTR(name.as_ptr()), CRED_TYPE_GENERIC, None) } {
                Ok(()) => Ok(()),
                Err(e) if not_found(&e) => Ok(()),
                Err(e) => Err(failed(e)),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_keys() {
        assert_eq!(validate_key("  key-1 \n").unwrap(), "key-1");
        for bad in ["", "   ", "a\r\nX-Evil: 1", &"k".repeat(1025)] {
            assert_eq!(validate_key(bad), Err(CliProxyError::InvalidKey), "{bad:?}");
        }
    }

    #[test]
    fn memory_store_round_trip() {
        let store = MemorySecretStore::default();
        let e = Endpoint::default();
        assert_eq!(store.management_key(&e).unwrap(), None);
        store.set_management_key(" k ", &e).unwrap();
        assert_eq!(store.management_key(&e).unwrap().as_deref(), Some("k"));
        store.remove_management_key(&e).unwrap();
        assert_eq!(store.management_key(&e).unwrap(), None);
    }
}
