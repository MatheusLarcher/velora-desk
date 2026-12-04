use std::{
    sync::Once,
    time::{Duration, Instant},
};

use base::config::keys::OPTION_KEEP_AWAKE_WHILE_RECEIVING;
use hbb_common::{
    config::{self, Config},
    log, ResultType,
};

#[path = "../keep_awake.rs"]
mod policy;

#[cfg(target_os = "windows")]
type HostWakeLock = crate::platform::WakeLock;
#[cfg(any(target_os = "linux", target_os = "macos"))]
type HostWakeLock = keepawake::AwakeHandle;

fn acquire() -> ResultType<HostWakeLock> {
    #[cfg(target_os = "windows")]
    return crate::platform::WakeLock::for_remote_availability();

    #[cfg(any(target_os = "linux", target_os = "macos"))]
    {
        let builder = |sleep: bool| {
            keepawake::Builder::new()
                .display(false)
                .idle(true)
                .sleep(sleep)
                .app_name(crate::get_app_name())
                .reason("Available for incoming remote connections")
                .create()
        };
        match builder(true) {
            Ok(handle) => Ok(handle),
            // The host runs in a system service without a login session, where polkit only
            // grants "idle" inhibitors; KDE also treats an idle block as "do not suspend".
            #[cfg(target_os = "linux")]
            Err(err) => {
                log::info!("host keep-awake: sleep inhibit refused, using idle only ({err})");
                Ok(builder(false)?)
            }
            #[cfg(target_os = "macos")]
            Err(err) => Err(err),
        }
    }
}

pub(crate) fn start() {
    static START: Once = Once::new();
    START.call_once(|| {
        if let Err(err) = std::thread::Builder::new()
            .name("host-keep-awake".into())
            .spawn(run)
        {
            log::error!("host keep-awake: could not start worker ({err})");
        }
    });
}

fn run() {
    // SetThreadExecutionState and its release must stay on this same OS thread.
    let mut handle = None;
    let mut retry_at = Instant::now();
    loop {
        let wanted = policy::should_hold(
            &Config::get_option(OPTION_KEEP_AWAKE_WHILE_RECEIVING),
            &Config::get_option("stop-service"),
            config::is_outgoing_only(),
        );
        if !wanted {
            if handle.take().is_some() {
                log::info!("host keep-awake: released");
            }
            retry_at = Instant::now();
        } else if handle.is_none() && Instant::now() >= retry_at {
            match acquire() {
                Ok(lock) => {
                    handle = Some(lock);
                    log::info!("host keep-awake: protecting incoming availability");
                }
                Err(err) => {
                    hbb_common::throttled_log!(Duration::from_secs(60), warn, "host keep-awake: could not inhibit sleep ({err})");
                    retry_at = Instant::now() + Duration::from_secs(30);
                }
            }
        }
        std::thread::sleep(Duration::from_secs(2));
    }
}
