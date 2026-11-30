use super::hub::routes;
use std::convert::Infallible;
use std::error::Error;
use std::future::{ready, Future};
use tokio::io::{AsyncRead, AsyncWrite};
use warp::hyper::server::accept::Accept;
use warp::hyper::service::make_service_fn;
use warp::hyper::{self, Server};

/// Helper RPC uses HTTP/1.1. Reject HTTP/2 before its frame parser, including on
/// peer-authorized sockets: route body limits do not bound empty h2 DATA frames.
pub(super) async fn serve_http1<I, S>(incoming: I, shutdown: S) -> Result<(), hyper::Error>
where
    I: Accept + Send + 'static,
    I::Conn: AsyncRead + AsyncWrite + Unpin + Send + 'static,
    I::Error: Into<Box<dyn Error + Send + Sync>>,
    S: Future<Output = ()> + Send + 'static,
{
    let routes = warp::service(routes());
    let service = make_service_fn(move |_: &I::Conn| ready(Ok::<_, Infallible>(routes.clone())));
    Server::builder(incoming)
        .http1_only(true)
        .serve(service)
        .with_graceful_shutdown(shutdown)
        .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::pin::Pin;
    use std::task::{Context, Poll};
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};
    use tokio::sync::{mpsc, oneshot};
    use tokio::time::timeout;

    struct Incoming(mpsc::Receiver<DuplexStream>);

    impl Accept for Incoming {
        type Conn = DuplexStream;
        type Error = std::io::Error;

        fn poll_accept(
            mut self: Pin<&mut Self>,
            context: &mut Context<'_>,
        ) -> Poll<Option<Result<Self::Conn, Self::Error>>> {
            self.0.poll_recv(context).map(|stream| stream.map(Ok))
        }
    }

    // Real Hyper parsing and Warp routes over bounded in-memory sockets; the
    // tests send a single HTTP/2 preface, never an unbounded resource payload.
    async fn response_for(request: &[u8]) -> Vec<u8> {
        let (mut client, server) = tokio::io::duplex(4096);
        let (send, receive) = mpsc::channel(1);
        let (stop, stopped) = oneshot::channel();
        let serving = tokio::spawn(serve_http1(Incoming(receive), async {
            let _ = stopped.await;
        }));
        send.send(server).await.unwrap();
        client.write_all(request).await.unwrap();
        let mut response = Vec::new();
        timeout(Duration::from_secs(3), client.read_to_end(&mut response))
            .await
            .expect("server response timed out")
            .unwrap();
        let _ = stop.send(());
        timeout(Duration::from_secs(3), serving)
            .await
            .expect("server shutdown timed out")
            .unwrap()
            .unwrap();
        response
    }

    #[tokio::test]
    async fn accepts_http1_and_runs_existing_routes() {
        let response = response_for(
            b"GET /audit-missing HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
        )
        .await;
        assert!(response.starts_with(b"HTTP/1.1 404"));
    }

    #[tokio::test]
    async fn keeps_origin_authorization_after_transport_change() {
        let response = response_for(
            b"GET /logs HTTP/1.1\r\nHost: localhost\r\nOrigin: https://example.com\r\nConnection: close\r\n\r\n",
        )
        .await;
        assert!(response.starts_with(b"HTTP/1.1 403"));
    }

    #[tokio::test]
    async fn rejects_http2_preface_without_negotiating_frames() {
        let response = response_for(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n").await;
        assert!(response.is_empty(), "HTTP/2 must close without SETTINGS");
    }
}
