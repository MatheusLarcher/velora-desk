use base::config::keys;
use hbb_common::{
    config, log,
    message_proto::{file_action, FileAction},
};

const APP_NAME: &str = "Velora";
const RENDEZVOUS_SERVER: &str = match option_env!("VELORA_RENDEZVOUS_SERVER") {
    Some(v) => v,
    None => "velora.larchertech.com",
};
const RS_PUB_KEY: &str = match option_env!("VELORA_RS_PUB_KEY") {
    Some(v) => v,
    None => "k4qh2qtb5Pu7PPelodmeP1H5pq4JjXIqnNjJiy2T+VU=",
};

pub const SOURCE_URL: &str = "https://github.com/MatheusLarcher/velora-desk";
/// Local option toggled by the user in the app; off unless they turn it on.
pub const OPTION_START_WITH_WINDOWS: &str = "velora-start-with-windows";

/// Mirrors the user's choice into HKCU\...\Run (per user, no admin). The entry opens
/// the normal, visible app window at login.
#[cfg(windows)]
pub fn apply_start_with_windows(enabled: bool) -> hbb_common::ResultType<()> {
    use winreg::{enums::*, RegKey};
    let run = RegKey::predef(HKEY_CURRENT_USER).open_subkey_with_flags(
        "Software\\Microsoft\\Windows\\CurrentVersion\\Run",
        KEY_SET_VALUE,
    )?;
    if enabled {
        let exe = std::env::current_exe()?;
        run.set_value(APP_NAME, &format!("\"{}\"", exe.display()))?;
    } else {
        match run.delete_value(APP_NAME) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
            _ => {}
        }
    }
    Ok(())
}

const SHORT_ID_MIN: u32 = 1000;
const SHORT_ID_SPAN: u32 = 9000;

fn is_short_id(id: &str) -> bool {
    id.len() == 4 && id.bytes().all(|b| b.is_ascii_digit()) && !id.starts_with('0')
}

/// The client is identified by a 4-digit ID. The first one is derived from the stock
/// RustDesk ID, so every process of this PC (server, UI, service) arrives at the same value.
pub fn ensure_short_id() {
    let id = config::Config::get_id();
    if id.is_empty() || is_short_id(&id) {
        return;
    }
    let hash = id
        .bytes()
        .fold(2166136261u32, |h, b| (h ^ b as u32).wrapping_mul(16777619));
    config::Config::set_id(&(SHORT_ID_MIN + hash % SHORT_ID_SPAN).to_string());
}

/// Replaces the ID after the server reports it is taken by another PC.
pub fn regenerate_short_id() {
    use hbb_common::rand::Rng;
    let old = config::Config::get_id();
    let new = hbb_common::rand::thread_rng()
        .gen_range(SHORT_ID_MIN..SHORT_ID_MIN + SHORT_ID_SPAN)
        .to_string();
    config::Config::set_id(&new);
    log::info!("id updated from {} to {}", old, new);
}

// No password ships in the binary: the first session is approved by a click on the
// controlled side, and only the user of that PC can set the permanent password.
pub fn apply_builtin() {
    *config::APP_NAME.write().unwrap() = APP_NAME.to_owned();
    let relay = format!("{}:{}", RENDEZVOUS_SERVER, config::RELAY_PORT);
    let overwrite = [
        (keys::OPTION_CUSTOM_RENDEZVOUS_SERVER, RENDEZVOUS_SERVER),
        (keys::OPTION_RELAY_SERVER, relay.as_str()),
        (keys::OPTION_KEY, RS_PUB_KEY),
        (keys::OPTION_ENABLE_CHECK_UPDATE, "N"),
        (keys::OPTION_ALLOW_AUTO_UPDATE, "N"),
        // The session window on the controlled side must always be visible.
        ("allow-hide-cm", "N"),
        (keys::OPTION_HIDE_TRAY, "N"),
    ];
    let mut settings = config::OVERWRITE_SETTINGS.write().unwrap();
    for (k, v) in overwrite {
        settings.insert(k.to_owned(), v.to_owned());
    }
    drop(settings);
    // No "Powered by" link to the upstream project in the interface.
    config::BUILTIN_SETTINGS
        .write()
        .unwrap()
        .insert("hide-powered-by-me".to_owned(), "Y".to_owned());
    // No account login: hides the Account tab, the Login buttons and the address book
    // and group tabs that need an account.
    config::HARD_SETTINGS
        .write()
        .unwrap()
        .insert("disable-account".to_owned(), "Y".to_owned());
    // Defaults the user can still change in Settings > Security.
    let mut defaults = config::DEFAULT_SETTINGS.write().unwrap();
    defaults.insert("allow-remote-config-modification".to_owned(), "Y".to_owned());
    // Only the permanent password by default; the user may enable the one-time
    // password, or both, in Settings.
    defaults.insert(
        keys::OPTION_VERIFICATION_METHOD.to_owned(),
        "use-permanent-password".to_owned(),
    );
}

const SAVED_PASSWORD_FILE: &str = "velora_saved_password";

/// The permanent password is stored as a hash, so a copy is kept, encrypted, to let
/// the user of this PC see the password again. It is written by whichever local
/// process set the password (main window or session window), so it lives in its own
/// file instead of the per-process local config.
pub fn remember_password(password: &str) {
    let path = config::Config::path(SAVED_PASSWORD_FILE);
    if password.is_empty() {
        std::fs::remove_file(&path).ok();
        return;
    }
    let enc = hbb_common::password_security::encrypt_str_or_original(password, "00", 128);
    if let Err(e) = std::fs::write(&path, enc) {
        log::warn!("Failed to keep the saved password: {e}");
    }
}

/// Empty when no local permanent password is set or it was set before this copy existed.
pub fn saved_password() -> String {
    if !crate::ui_interface::is_local_permanent_password_set() {
        return String::new();
    }
    match std::fs::read_to_string(config::Config::path(SAVED_PASSWORD_FILE)) {
        Ok(enc) => hbb_common::password_security::decrypt_str_or_original(enc.trim(), "00").0,
        Err(_) => String::new(),
    }
}

/// Folder chosen in Settings for files received through the session chat.
pub const OPTION_CHAT_FILES_DIR: &str = "velora-chat-files-dir";
/// Destination the controlling side sends for a chat file; this device decides the folder.
pub const CHAT_FILE_PREFIX: &str = "velora-chat:";

/// The configured folder, or the Downloads folder of the user of this device.
pub fn chat_files_dir() -> std::path::PathBuf {
    // Android only writes inside the app folder; the app then moves the file to
    // Downloads/Velora, so no custom folder applies there.
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        config::Config::get_home().join("Download")
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let custom = config::Config::get_option(OPTION_CHAT_FILES_DIR);
        if !custom.trim().is_empty() {
            return std::path::PathBuf::from(custom.trim());
        }
        crate::platform::get_active_user_home()
            .unwrap_or_else(config::Config::get_home)
            .join("Downloads")
    }
}

/// Full path for a chat file named by the peer. Only the file name is kept, so the peer
/// cannot write outside the folder, and an existing file is never overwritten.
pub fn chat_file_target(peer_name: &str) -> Option<String> {
    // Characters Windows refuses in a name (':' would also open an alternate data stream).
    let name: String = peer_name
        .rsplit(|c| c == '/' || c == '\\')
        .next()
        .unwrap_or_default()
        .chars()
        .map(|c| match c {
            '<' | '>' | ':' | '"' | '|' | '?' | '*' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .collect();
    let name = name.trim();
    if name.is_empty() || name == "." || name == ".." {
        return None;
    }
    let dir = chat_files_dir();
    if let Err(e) = std::fs::create_dir_all(&dir) {
        log::warn!("Failed to create the chat files folder {:?}: {e}", dir);
        return None;
    }
    let candidate = dir.join(name);
    if !candidate.exists() {
        return Some(candidate.to_string_lossy().into_owned());
    }
    let path = std::path::Path::new(name);
    let stem = path.file_stem().map(|s| s.to_string_lossy().into_owned());
    let ext = path.extension().map(|s| s.to_string_lossy().into_owned());
    for n in 1..1000 {
        let numbered = match (&stem, &ext) {
            (Some(s), Some(e)) => format!("{s} ({n}).{e}"),
            _ => format!("{name} ({n})"),
        };
        let candidate = dir.join(numbered);
        if !candidate.exists() {
            return Some(candidate.to_string_lossy().into_owned());
        }
    }
    None
}

/// Same as `CHAT_FILE_PREFIX`, for a copy of the Velora app itself: the receiving PC opens
/// the folder with the file selected.
pub const CHAT_APP_PREFIX: &str = "velora-chat-app:";
/// Path the controlling side asks for to download a file the controlled side offered.
pub const CHAT_OFFER_PREFIX: &str = "velora-offer:";
/// Chat texts that carry file events instead of words. They never reach the peer as typed
/// text and the interface does not show them.
pub const CHAT_CONTROL_PREFIX: &str = "\u{1}velora:";
const CHAT_CONTROL_OFFER: &str = "\u{1}velora:offer:";
const CHAT_CONTROL_RECEIVED: &str = "\u{1}velora:received:";

/// What the connection does with a file action of the peer.
pub enum ChatFileAction {
    /// Not a chat file: the usual permission rules apply.
    NotChat,
    /// A chat file. `local_path` is true when the path was chosen on this device, not by
    /// the peer.
    Handle { local_path: bool },
    /// A chat file that cannot be served: (job id, error).
    Reject(i32, &'static str),
}

/// Files sent through the chat of one connection, in both directions.
#[derive(Default)]
pub struct ChatFiles {
    /// Files the user of this device offered to the peer: token -> local path.
    offers: std::collections::HashMap<String, String>,
    /// Peer uploads being written here: job id -> (target path, is the app).
    writes: std::collections::HashMap<i32, (String, bool)>,
    /// Offered files being read by the peer.
    reads: std::collections::HashSet<i32>,
}

impl ChatFiles {
    /// Chat text written on this device, before it goes to the peer. An offer keeps the
    /// local path here and only a token travels. `None` drops the text.
    pub fn outgoing_chat(&mut self, text: String) -> Option<String> {
        let Some(json) = text.strip_prefix(CHAT_CONTROL_OFFER) else {
            return if text.starts_with(CHAT_CONTROL_PREFIX) {
                None
            } else {
                Some(text)
            };
        };
        let v: serde_json::Value = match serde_json::from_str(json) {
            Ok(v) => v,
            Err(e) => {
                log::warn!("Invalid chat file offer: {e}");
                return None;
            }
        };
        let path = v["path"].as_str().unwrap_or_default().to_owned();
        if path.is_empty() {
            return None;
        }
        let token = format!("{:016x}", hbb_common::rand::random::<u64>());
        let offer = serde_json::json!({
            "token": token,
            "name": v["name"],
            "size": v["size"],
            "app": v["app"],
        });
        self.offers.insert(token, path);
        Some(format!("{CHAT_CONTROL_OFFER}{offer}"))
    }

    /// Recognizes the file actions of chat files and rewrites their paths.
    pub fn file_action(&mut self, fa: &mut FileAction, file_allowed: bool) -> ChatFileAction {
        match fa.union.as_mut() {
            Some(file_action::Union::Receive(r)) if file_allowed => {
                let (name, app) = if let Some(n) = r.path.strip_prefix(CHAT_APP_PREFIX) {
                    (n.to_owned(), true)
                } else if let Some(n) = r.path.strip_prefix(CHAT_FILE_PREFIX) {
                    (n.to_owned(), false)
                } else {
                    return ChatFileAction::NotChat;
                };
                match chat_file_target(&name) {
                    Some(target) => {
                        self.writes.insert(r.id, (target.clone(), app));
                        r.path = target;
                        ChatFileAction::Handle { local_path: false }
                    }
                    None => ChatFileAction::Reject(r.id, "Failed to save the file"),
                }
            }
            Some(file_action::Union::Send(s)) => {
                let Some(token) = s.path.strip_prefix(CHAT_OFFER_PREFIX) else {
                    return ChatFileAction::NotChat;
                };
                match self.offers.get(token) {
                    Some(path) => {
                        s.path = path.clone();
                        self.reads.insert(s.id);
                        ChatFileAction::Handle { local_path: true }
                    }
                    None => ChatFileAction::Reject(s.id, "The file is no longer available"),
                }
            }
            Some(file_action::Union::Cancel(c)) if self.is_job(c.id) => {
                self.forget(c.id);
                ChatFileAction::Handle { local_path: false }
            }
            Some(file_action::Union::SendConfirm(c)) if self.is_job(c.id) => {
                ChatFileAction::Handle { local_path: false }
            }
            _ => ChatFileAction::NotChat,
        }
    }

    fn is_job(&self, id: i32) -> bool {
        self.writes.contains_key(&id) || self.reads.contains(&id)
    }

    pub fn forget(&mut self, id: i32) {
        self.writes.remove(&id);
        self.reads.remove(&id);
    }

    /// After the last block of an upload: the message that tells the interface of this
    /// device where the file is.
    pub fn write_done(&mut self, id: i32) -> Option<String> {
        let (path, app) = self.writes.remove(&id)?;
        let name = std::path::Path::new(&path)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let event = serde_json::json!({ "path": path, "name": name, "app": app });
        Some(format!("{CHAT_CONTROL_RECEIVED}{event}"))
    }
}

/// True when this copy runs from somewhere else than the installation of this PC. Such a
/// copy cannot talk to the installed service (it rejects other binaries), so the screen
/// would stay "not ready" until the installation is updated with this copy.
pub fn running_outside_installation() -> bool {
    #[cfg(windows)]
    {
        let (_, _, _, installed_exe) = crate::platform::windows::get_install_info();
        if std::fs::metadata(&installed_exe).is_err() {
            return false;
        }
        let norm = |p: &std::path::Path| {
            p.canonicalize()
                .unwrap_or_else(|_| p.to_path_buf())
                .to_string_lossy()
                .to_lowercase()
        };
        match std::env::current_exe() {
            Ok(cur) => norm(&cur) != norm(std::path::Path::new(&installed_exe)),
            Err(_) => false,
        }
    }
    #[cfg(not(windows))]
    {
        false
    }
}
