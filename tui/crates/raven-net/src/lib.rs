//! The network side of raven-tui: the server address, the one HTTP client factory with the
//! loopback guard (plan §3), requests to our own API with the bearer token, and the sync
//! engine — ports of `shared/notesEngine/src/sync/*`. Every request is built by
//! [`HttpClient::request`]; nothing else in the workspace opens a socket.

pub mod api;
pub mod guard;
pub mod refine;
pub mod remote;
pub mod scheduler;
pub mod server;
pub mod status;
pub mod sync;
pub mod wire;

pub use api::{ApiClient, ApiError, parse_server_url};
pub use guard::{HttpClient, NetError, Policy};
pub use reqwest::Method;
pub use scheduler::Scheduler;
pub use server::{
    LOCAL_API_URL, PROD_API_URL, is_loopback_url, is_production_url, loopback_origin, resolve_api_url,
};
pub use status::{ErrorKind, Observer, Progress, Status, StatusStore};
pub use sync::{Engine, SyncError, count_pending};
