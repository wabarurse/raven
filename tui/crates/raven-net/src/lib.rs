//! The network side of raven-tui. Phase 1 ships only what every later call goes through: the
//! server address, and the one HTTP client factory with the loopback guard (plan §3). Sync,
//! blobs and the rest arrive in phase 3 and must build their requests with [`HttpClient::request`].

pub mod guard;
pub mod server;

pub use guard::{HttpClient, NetError, Policy};
pub use reqwest::Method;
pub use server::{LOCAL_API_URL, PROD_API_URL, is_loopback_url, loopback_origin, resolve_api_url};
