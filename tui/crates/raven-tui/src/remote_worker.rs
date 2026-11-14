//! The remote thread (phase 9): the server-held data the desktop reads through `apiFetch` —
//! handwritten notes and their page previews, the links of `/api/links`, the connections of
//! settings. Notes stay local-first and never come through here.
//!
//! Requests run side by side on one small tokio runtime, so a page preview on a slow link does
//! not hold up the list. Every call goes through raven-net's [`ApiClient`] — the guarded client
//! with the bearer token on our own origin — which follows the server and token settings change
//! to ([`RemoteRequest::SetServer`], [`RemoteRequest::SetToken`]). Answers come back as
//! [`Event::Remote`]. Polling is the app's: it asks again when its own timer says so, and only
//! while a screen that shows the answer is open.

use crossbeam_channel::Sender;
use raven_net::remote::{Connection, Hnote, HnotePage, Link, LinkBody};
use raven_net::{ApiClient, ApiError, HttpClient, Policy};
use raven_store::{BlobDir, Secret};

use crate::event::Event;

/// Why a request failed, in the words a screen shows (`errorMessage`), and whether the server
/// rejected the api token (a settings problem, said apart).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteError {
    pub message: String,
    pub token_rejected: bool,
}

/// Said when the server cannot be reached at all (the desktop shows the browser's own words,
/// "Load failed"; the operating system's here would differ between machines).
pub const UNREACHABLE: &str = "could not reach the server.";

impl From<ApiError> for RemoteError {
    fn from(error: ApiError) -> Self {
        let message = match &error {
            ApiError::Network { .. } => UNREACHABLE.to_owned(),
            other => other.to_string(),
        };
        Self { token_rejected: error.is_token_rejected(), message }
    }
}

pub type Answer<T> = Result<T, RemoteError>;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RemoteRequest {
    /// `GET /api/hnotes`.
    Hnotes,
    /// `GET /api/hnotes/{id}`.
    Hnote {
        id: String,
    },
    /// `GET /api/hnotes/{id}/pages`.
    Pages {
        id: String,
    },
    /// Fetch a page's preview at `url` into the blob cache under the stem `key`
    /// (`fetchApiImage`); the file gets the extension of what arrived.
    Preview {
        key: String,
        url: String,
    },
    /// `PATCH /api/hnotes/{id}` with `is_pinned`.
    BookmarkHnote {
        id: String,
        on: bool,
    },
    /// `GET /api/links`: every link, for the picker's order and the graph.
    Links,
    /// `GET /api/links?entity_type=…&entity_id=…`.
    LinksFor {
        kind: String,
        id: String,
    },
    CreateLink(LinkBody),
    DeleteLink {
        id: String,
    },
    /// `GET /api/connections`.
    Connections,
    DeleteConnection {
        id: String,
    },
    /// `GET /api/connections/google/start`: the consent address, to be opened by the app.
    GoogleStart,
    /// Talk to this server from the next request on.
    SetServer(String),
    /// Send this token from the next request on.
    SetToken(Secret),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RemoteEvent {
    Hnotes(Answer<Vec<Hnote>>),
    Hnote {
        id: String,
        answer: Answer<Hnote>,
    },
    Pages {
        id: String,
        answer: Answer<Vec<HnotePage>>,
    },
    /// The preview asked for under `key` is in the blob cache at this path, or why not.
    Preview {
        key: String,
        answer: Answer<String>,
    },
    Bookmarked {
        id: String,
        answer: Answer<Hnote>,
    },
    Links(Answer<Vec<Link>>),
    LinksFor {
        kind: String,
        id: String,
        answer: Answer<Vec<Link>>,
    },
    LinkCreated(Answer<Link>),
    LinkDeleted {
        id: String,
        answer: Answer<()>,
    },
    Connections(Answer<Vec<Connection>>),
    ConnectionDeleted {
        id: String,
        answer: Answer<()>,
    },
    GoogleStarted(Answer<String>),
}

/// The extension a picture's bytes call for, so the system viewer (`o`) knows what it opens.
pub fn picture_extension(bytes: &[u8]) -> &'static str {
    match image::guess_format(bytes) {
        Ok(image::ImageFormat::Png) => "png",
        Ok(image::ImageFormat::Jpeg) => "jpg",
        Ok(image::ImageFormat::Gif) => "gif",
        Ok(image::ImageFormat::WebP) => "webp",
        _ => "img",
    }
}

/// Carries out one request. `None` for the two that only change the client.
pub async fn handle(api: &ApiClient, blobs: &BlobDir, request: RemoteRequest) -> Option<RemoteEvent> {
    let event = match request {
        RemoteRequest::Hnotes => RemoteEvent::Hnotes(api.list_hnotes().await.map_err(Into::into)),
        RemoteRequest::Hnote { id } => {
            let answer = api.get_hnote(&id).await.map_err(Into::into);
            RemoteEvent::Hnote { id, answer }
        }
        RemoteRequest::Pages { id } => {
            let answer = api.hnote_pages(&id).await.map_err(Into::into);
            RemoteEvent::Pages { id, answer }
        }
        RemoteRequest::Preview { key, url } => {
            // A `data:` preview is decoded here: it never reaches the network.
            let fetched = match crate::attach::worker::data_uri(&url) {
                Some((_, bytes)) => Ok(bytes),
                None => api.hnote_image(&url).await,
            };
            let answer = match fetched {
                Ok(bytes) => {
                    let rel = format!("{key}.{}", picture_extension(&bytes));
                    blobs
                        .write(&rel, &bytes)
                        .map(|()| rel)
                        .map_err(|error| RemoteError { message: error.to_string(), token_rejected: false })
                }
                Err(error) => Err(error.into()),
            };
            RemoteEvent::Preview { key, answer }
        }
        RemoteRequest::BookmarkHnote { id, on } => {
            let answer = api.bookmark_hnote(&id, on).await.map_err(Into::into);
            RemoteEvent::Bookmarked { id, answer }
        }
        RemoteRequest::Links => RemoteEvent::Links(api.list_links().await.map_err(Into::into)),
        RemoteRequest::LinksFor { kind, id } => {
            let answer = api.links_for(&kind, &id).await.map_err(Into::into);
            RemoteEvent::LinksFor { kind, id, answer }
        }
        RemoteRequest::CreateLink(body) => {
            RemoteEvent::LinkCreated(api.create_link(&body).await.map_err(Into::into))
        }
        RemoteRequest::DeleteLink { id } => {
            let answer = api.delete_link(&id).await.map_err(Into::into);
            RemoteEvent::LinkDeleted { id, answer }
        }
        RemoteRequest::Connections => {
            RemoteEvent::Connections(api.list_connections().await.map_err(Into::into))
        }
        RemoteRequest::DeleteConnection { id } => {
            let answer = api.delete_connection(&id).await.map_err(Into::into);
            RemoteEvent::ConnectionDeleted { id, answer }
        }
        RemoteRequest::GoogleStart => {
            RemoteEvent::GoogleStarted(api.google_start().await.map_err(Into::into))
        }
        RemoteRequest::SetServer(server) => {
            api.set_base(&server);
            return None;
        }
        RemoteRequest::SetToken(token) => {
            api.set_token(token);
            return None;
        }
    };
    Some(event)
}

/// What the thread needs to build its client (built there, as the sync thread's is: the system
/// trust store takes longer to read than the first frame may wait).
pub struct Launch {
    pub blobs_dir: std::path::PathBuf,
    pub policy: Policy,
    pub server: String,
    pub token: Secret,
}

/// The running thread. It ends when the [`Remote`] handle is dropped; a request still on the
/// network is dropped with it (nothing it does is a local write but a cached preview).
pub struct Remote {
    requests: tokio::sync::mpsc::UnboundedSender<RemoteRequest>,
}

impl Remote {
    pub fn send(&self, request: RemoteRequest) {
        let _ = self.requests.send(request);
    }
}

pub fn spawn(launch: Launch, events: Sender<Event>) -> Remote {
    let (requests, mut incoming) = tokio::sync::mpsc::unbounded_channel::<RemoteRequest>();
    let _ = std::thread::Builder::new()
        .name("remote".to_owned())
        .spawn(move || {
            let Ok(runtime) = tokio::runtime::Builder::new_current_thread().enable_all().build() else {
                return;
            };
            let Ok(http) = HttpClient::new(launch.policy) else { return };
            let api = ApiClient::new(http, &launch.server, launch.token);
            let blobs = BlobDir::new(launch.blobs_dir);
            runtime.block_on(async move {
                while let Some(request) = incoming.recv().await {
                    // The client's settings change in order, before anything sent after them.
                    if matches!(request, RemoteRequest::SetServer(_) | RemoteRequest::SetToken(_)) {
                        handle(&api, &blobs, request).await;
                        continue;
                    }
                    let (api, blobs, events) = (api.clone(), blobs.clone(), events.clone());
                    tokio::spawn(async move {
                        if let Some(event) = handle(&api, &blobs, request).await {
                            let _ = events.send(Event::Remote(event));
                        }
                    });
                }
            });
        })
        .ok();
    Remote { requests }
}

#[cfg(test)]
mod tests {
    use raven_net::{ApiClient, HttpClient, PROD_API_URL, Policy};
    use raven_store::{BlobDir, Secret};

    use super::*;

    fn block_on<T>(future: impl std::future::Future<Output = T>) -> T {
        tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime").block_on(future)
    }

    /// Every request of this thread goes through the guarded client: under the loopback guard
    /// (every test) and in a dev run (`IS_DEV`), the production server and Google are refused
    /// before a socket is opened, and the refusal is recorded.
    #[test]
    fn the_guard_keeps_production_and_google_out_of_reach() {
        let blobs = BlobDir::new(std::env::temp_dir().join("raven-tui-remote-guard-unused"));
        for policy in [Policy::LoopbackOnly, Policy::NoProduction] {
            let http = HttpClient::new(policy).expect("a client");
            let api = ApiClient::new(http, PROD_API_URL, Secret::new("t"));
            for request in [
                RemoteRequest::Hnotes,
                RemoteRequest::Links,
                RemoteRequest::Connections,
                RemoteRequest::GoogleStart,
                RemoteRequest::Preview {
                    key: "k".into(),
                    url: format!("{PROD_API_URL}/api/hnotes/a/preview"),
                },
            ] {
                let event = block_on(handle(&api, &blobs, request.clone())).expect("an answer");
                let failed = match event {
                    RemoteEvent::Hnotes(answer) => answer.is_err(),
                    RemoteEvent::Links(answer) => answer.is_err(),
                    RemoteEvent::Connections(answer) => answer.is_err(),
                    RemoteEvent::GoogleStarted(answer) => answer.is_err(),
                    RemoteEvent::Preview { answer, .. } => answer.is_err(),
                    other => panic!("unexpected {other:?}"),
                };
                assert!(failed, "{request:?} under {policy:?}");
            }
            assert_eq!(api.http().requests(), 0, "nothing was sent under {policy:?}");
            assert_eq!(api.http().blocked().len(), 5, "{:?}", api.http().blocked());
        }
        // Under the loopback guard a Google address is refused too (the app never fetches it,
        // it only hands it to the browser — this is the guard behind that rule).
        let http = HttpClient::new(Policy::LoopbackOnly).expect("a client");
        let api = ApiClient::new(http, "http://127.0.0.1:9", Secret::default());
        let url = "https://accounts.google.com/o/oauth2/auth".to_owned();
        let event = block_on(handle(&api, &blobs, RemoteRequest::Preview { key: "k".into(), url }));
        assert!(matches!(event, Some(RemoteEvent::Preview { answer: Err(_), .. })));
        assert_eq!(api.http().blocked(), ["https://accounts.google.com/o/oauth2/auth"]);
    }

    #[test]
    fn a_data_preview_never_reaches_the_network() {
        let dir = tempfile::tempdir().expect("a temp dir");
        let blobs = BlobDir::new(dir.path().to_path_buf());
        let http = HttpClient::new(Policy::LoopbackOnly).expect("a client");
        let api = ApiClient::new(http, "http://127.0.0.1:9", Secret::default());
        let png = "data:image/png;base64,iVBORw0KGgo=";
        let event = block_on(handle(
            &api,
            &blobs,
            RemoteRequest::Preview { key: "hnotes/a/p".into(), url: png.into() },
        ));
        assert_eq!(
            event,
            Some(RemoteEvent::Preview { key: "hnotes/a/p".into(), answer: Ok("hnotes/a/p.png".into()) })
        );
        assert_eq!(api.http().requests(), 0);
        assert!(blobs.has("hnotes/a/p.png"));
    }
}
