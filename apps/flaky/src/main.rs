//! A deliberately flaky service for the retry demo.
//!
//! GET /  fails with 500 on attempts 1 and 2, succeeds on attempt 3, then the
//!        counter resets. Without a mesh, the caller sees the 500s. With the
//!        mesh's retry policy, Envoy (the waypoint) retries for the caller.
//! POST /reset  sets the counter back to 0.
//!
//! Each response shows the caller's IP: the frontend pod's own IP when called
//! directly, or the waypoint proxy's IP when the mesh sits in between. The
//! success response also shows the time between attempts (the mesh's jittered
//! exponential backoff).

use axum::{
    Router,
    extract::{ConnectInfo, State},
    http::StatusCode,
    routing::{get, post},
};
use std::{
    net::SocketAddr,
    sync::{Arc, Mutex},
    time::Instant,
};

const SUCCEED_ON: u32 = 3;

#[derive(Default)]
struct Counter {
    attempts: u32,
    last: Option<Instant>,
    gaps_ms: Vec<u128>,
}

type Shared = Arc<Mutex<Counter>>;

async fn flaky(
    State(state): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
) -> (StatusCode, String) {
    let mut c = state.lock().unwrap();
    let now = Instant::now();
    if let Some(last) = c.last {
        let gap = now.duration_since(last).as_millis();
        c.gaps_ms.push(gap);
    }
    c.last = Some(now);
    c.attempts += 1;
    let n = c.attempts;
    let caller = peer.ip();
    println!("attempt {n}/{SUCCEED_ON} from {caller}");

    if n < SUCCEED_ON {
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("attempt {n} from {caller}: failing on purpose (succeeds on attempt {SUCCEED_ON})\n"),
        );
    }

    let body = format!(
        "attempt {n} from {caller}: OK\nms between attempts: {:?}\n",
        c.gaps_ms
    );
    *c = Counter::default();
    (StatusCode::OK, body)
}

async fn reset(State(state): State<Shared>) -> &'static str {
    *state.lock().unwrap() = Counter::default();
    println!("counter reset");
    "counter reset\n"
}

#[tokio::main]
async fn main() {
    let app = Router::new()
        .route("/", get(flaky))
        .route("/reset", post(reset))
        .with_state(Shared::default());

    let listener = tokio::net::TcpListener::bind("0.0.0.0:8080").await.unwrap();
    println!("listening on :8080");
    axum::serve(listener, app.into_make_service_with_connect_info::<SocketAddr>())
        .with_graceful_shutdown(async {
            use tokio::signal::unix::{SignalKind, signal};
            signal(SignalKind::terminate()).unwrap().recv().await;
        })
        .await
        .unwrap();
}
