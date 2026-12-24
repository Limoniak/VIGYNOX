//! Tests d'intégration contre un faux Frigate (wiremock, HTTP local).

use crate::model::{ReviewMsg, ReviewMsgKind};
use crate::net::{AuthKind, Route, ServerConn, ServerSecrets, ServerSettings};
use crate::notify::{self, Rule};
use crate::proxy::{MediaProxy, Servers};
use crate::store::Store;
use crate::Error;
use std::sync::Arc;
use wiremock::matchers::{body_json, header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

fn settings(local: Option<String>, remote: Option<String>, auth: AuthKind) -> ServerSettings {
    ServerSettings {
        id: 1,
        name: "test".into(),
        local_url: local,
        remote_url: remote,
        auth_kind: auth,
        username: Some("admin".into()),
        local_tls_pin: None,
    }
}

fn secrets() -> ServerSecrets {
    ServerSecrets {
        password: Some("pw".into()),
        remote_headers: vec![("X-Pangolin-Token".into(), "jeton".into())],
        ..Default::default()
    }
}

async fn version_ok(server: &MockServer) {
    Mock::given(method("GET"))
        .and(path("/api/version"))
        .respond_with(ResponseTemplate::new(200).set_body_string("0.19.0"))
        .mount(server)
        .await;
}

#[tokio::test]
async fn falls_back_to_remote_and_keeps_headers_off_lan() {
    let local = MockServer::start().await;
    let remote = MockServer::start().await;
    version_ok(&local).await;
    version_ok(&remote).await;

    // Local joignable : en-tête Pangolin absent.
    let conn = ServerConn::build(&settings(Some(local.uri()), Some(remote.uri()), AuthKind::None), &secrets()).unwrap();
    assert_eq!(conn.probe().await.unwrap(), Route::Local);
    conn.ensure_session().await.unwrap();
    for req in local.received_requests().await.unwrap() {
        assert!(req.headers.get("x-pangolin-token").is_none(), "jeton envoyé sur le LAN");
    }

    // Local injoignable : bascule sur le distant, avec l'en-tête.
    let conn = ServerConn::build(
        &settings(Some("http://127.0.0.1:1".into()), Some(remote.uri()), AuthKind::None),
        &secrets(),
    )
    .unwrap();
    assert_eq!(conn.probe().await.unwrap(), Route::Remote);
    let reqs = remote.received_requests().await.unwrap();
    assert_eq!(reqs.last().unwrap().headers.get("x-pangolin-token").unwrap(), "jeton");
}

#[tokio::test]
async fn relogs_once_when_frigate_session_expires() {
    let local = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/login"))
        .and(body_json(serde_json::json!({"user": "admin", "password": "pw"})))
        .respond_with(ResponseTemplate::new(200).insert_header("set-cookie", "frigate_token=jwt; Path=/; HttpOnly"))
        .expect(1)
        .mount(&local)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/stats"))
        .and(header("cookie", "frigate_token=jwt"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({"cameras": {}})))
        .with_priority(1)
        .mount(&local)
        .await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(401))
        .with_priority(10)
        .mount(&local)
        .await;

    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::Frigate), &secrets()).unwrap();
    let stats: crate::model::Stats = conn.get_json("/api/stats").await.unwrap();
    assert!(stats.cameras.is_empty());
}

#[tokio::test]
async fn wrong_password_is_reported() {
    let local = MockServer::start().await;
    Mock::given(method("POST")).and(path("/api/login")).respond_with(ResponseTemplate::new(401)).mount(&local).await;
    Mock::given(method("GET")).respond_with(ResponseTemplate::new(401)).mount(&local).await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::Frigate), &secrets()).unwrap();
    assert!(matches!(conn.get_json::<serde_json::Value>("/api/stats").await, Err(Error::BadCredentials)));
}

#[tokio::test]
async fn sso_redirect_is_detected_and_never_followed() {
    let remote = MockServer::start().await;
    let auth = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(302).insert_header("location", format!("{}/auth/login", auth.uri())))
        .mount(&remote)
        .await;
    let conn = ServerConn::build(&settings(None, Some(remote.uri()), AuthKind::None), &secrets()).unwrap();
    assert!(matches!(conn.probe().await, Err(Error::AuthRequired)));
    assert!(auth.received_requests().await.unwrap().is_empty(), "redirection suivie, jeton exposé");

    // Page de login servie directement en 200 HTML.
    let html = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "text/html; charset=utf-8"))
        .mount(&html)
        .await;
    let conn = ServerConn::build(&settings(None, Some(html.uri()), AuthKind::None), &secrets()).unwrap();
    assert!(matches!(conn.probe().await, Err(Error::AuthRequired)));
}

#[tokio::test]
async fn night_hours_turn_home_into_night_only() {
    let (store, _dir) = store().await;
    let at = |h| chrono::NaiveTime::from_hms_opt(h, 0, 0).unwrap();
    let hours = |a: &str, b: &str| Some((a.to_owned(), b.to_owned()));
    assert_eq!(store.mode(at(23)).await.unwrap(), 0, "coupé au départ");
    store.set_mode(2, at(12)).await.unwrap();
    assert_eq!(store.mode(at(12)).await.unwrap(), 2, "à la main, sans horaire");

    store.set_night_hours(hours("22:30", "07:00")).await.unwrap();
    assert_eq!(store.mode(at(12)).await.unwrap(), 0, "l'horaire prend le relais");
    for (h, mode) in [(22, 0), (23, 2), (6, 2), (7, 0)] {
        assert_eq!(store.mode(at(h)).await.unwrap(), mode, "{h} h");
    }
    store.set_mode(1, at(23)).await.unwrap();
    assert_eq!(store.mode(at(23)).await.unwrap(), 1, "absent n'est pas touché");
    store.set_mode(2, at(23)).await.unwrap();
    assert_eq!((store.mode(at(23)).await.unwrap(), store.mode(at(8)).await.unwrap()), (2, 0), "revient le matin");

    assert!(store.set_night_hours(hours("22:00", "22:00")).await.is_err());
    assert!(store.set_night_hours(hours("25:00", "07:00")).await.is_err());
    assert_eq!(store.night_hours().await.unwrap(), hours("22:30", "07:00"), "refus : horaire gardé");
    store.set_night_hours(None).await.unwrap();
    assert_eq!((store.night_hours().await.unwrap(), store.mode(at(23)).await.unwrap()), (None, 0));
}

async fn store() -> (Store, tempfile::TempDir) {
    let dir = tempfile::tempdir().unwrap();
    (Store::open(&dir.path().join("t.db")).await.unwrap(), dir)
}

fn alert_msg(kind: ReviewMsgKind, with_summary: bool) -> ReviewMsg {
    let meta = with_summary.then(|| serde_json::json!({"title": "Livreur au portail", "shortSummary": "Un livreur dépose un colis."}));
    serde_json::from_value(serde_json::json!({
        "type": match kind { ReviewMsgKind::Genai => "genai", ReviewMsgKind::New => "new", _ => "end" },
        "before": {},
        "after": {
            "id": "1718000000.5-xyz", "camera": "portail", "start_time": 1718000000.5,
            "severity": "alert", "thumb_path": "/media/frigate/clips/review/thumb-portail-xyz.webp",
            "data": { "detections": ["ev1"], "objects": ["person"], "zones": ["entree"], "metadata": meta }
        }
    }))
    .unwrap()
}

/// La notification décidée tout de suite, s'il y en a une.
async fn decide(conn: &ServerConn, store: &Store, msg: &ReviewMsg, ts: f64, now: chrono::NaiveDateTime) -> Option<notify::NotificationRequest> {
    match notify::handle(conn, store, msg, ts, now).await.unwrap() {
        notify::Outcome::Notify(n) => Some(*n),
        _ => None,
    }
}

#[tokio::test]
async fn cooldown_modes_and_style() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(12, 0, 0).unwrap();
    let t0 = 1718000001.0;
    let msg = |id: &str| {
        let mut m = alert_msg(ReviewMsgKind::New, false);
        m.after.id = id.into();
        m
    };
    store.save_rule(&Rule { id: 1, cooldown_min: 5, ..Rule::default() }).await.unwrap();
    // Règle « absent » seulement, plus insistante.
    store.save_rule(&Rule { style: "urgent".into(), modes: 0b010, ..Rule::default() }).await.unwrap();
    store.set_camera_labels(1, &[("portail".to_owned(), "Grand portail".to_owned())].into()).await.unwrap();

    let n = decide(&conn, &store, &msg("a"), t0, now).await.unwrap();
    assert_eq!((n.style.as_str(), n.title.as_str()), ("normal", "Grand portail : personne"));
    assert!(decide(&conn, &store, &msg("b"), t0 + 60.0, now).await.is_none(), "anti-rafale");
    store.set_setting("mode", "1").await.unwrap();
    assert_eq!(decide(&conn, &store, &msg("c"), t0 + 90.0, now).await.unwrap().style, "urgent");
    store.set_setting("mode", "0").await.unwrap();
    assert!(decide(&conn, &store, &msg("d"), t0 + 400.0, now).await.is_some(), "délai écoulé");

    // Rattrapage d'une alerte finie depuis longtemps : affichée sans sonner.
    let mut old = msg("e");
    old.after.end_time = Some(old.after.start_time + 5.0);
    assert_eq!(decide(&conn, &store, &old, t0 + 3600.0, now).await.unwrap().style, "silent");
    // Commencée à 6 h pendant les heures silencieuses, rattrapée à midi : rien.
    store.save_rule(&Rule { id: 1, quiet_from: Some("22:00".into()), quiet_to: Some("07:00".into()), ..Rule::default() }).await.unwrap();
    assert!(decide(&conn, &store, &msg("f"), t0 + 6.0 * 3600.0, now).await.is_none());
}

#[tokio::test]
async fn confirmation_waits_then_reads_the_object_again() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    let start = 1718000000.5;
    let event = |end: Option<f64>| serde_json::json!({"id": "ev1", "label": "person", "camera": "portail", "start_time": start, "end_time": end});
    Mock::given(method("GET")).and(path("/api/events/ev1")).respond_with(ResponseTemplate::new(200).set_body_json(event(Some(start + 2.0))))
        .up_to_n_times(1).mount(&local).await;
    Mock::given(method("GET")).and(path("/api/events/ev1")).respond_with(ResponseTemplate::new(200).set_body_json(event(None))).mount(&local).await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(12, 0, 0).unwrap();
    store.save_rule(&Rule { id: 1, confirm_secs: 8, ..Rule::default() }).await.unwrap();
    let msg = alert_msg(ReviewMsgKind::New, false);
    match notify::handle(&conn, &store, &msg, start + 1.0, now).await.unwrap() {
        notify::Outcome::Later(s) => assert!((s - 7.0).abs() < 0.01, "{s}"),
        o => panic!("{o:?}"),
    }
    assert!(decide(&conn, &store, &msg, start + 8.0, now).await.is_none(), "parti au bout de 2 s");
    assert!(decide(&conn, &store, &msg, start + 9.0, now).await.is_some(), "toujours là");
}

/// Image au choix de la règle : le bon objet, le même après la mise à jour GenAI, et un repli s'il manque.
#[tokio::test]
async fn image_follows_the_rule_choice() {
    use wiremock::matchers::query_param;
    let local = MockServer::start().await;
    version_ok(&local).await;
    for (id, label, score) in [("ev1", "car", 0.95), ("ev2", "person", 0.8)] {
        let ev = serde_json::json!({"id": id, "label": label, "camera": "portail", "data": {"score": score}});
        Mock::given(path(format!("/api/events/{id}"))).respond_with(ResponseTemplate::new(200).set_body_json(ev)).mount(&local).await;
    }
    for (crop, bbox, body) in [("1", "0", "zoom"), ("0", "0", "full"), ("0", "1", "boxed")] {
        Mock::given(path("/api/events/ev2/snapshot.jpg"))
            .and(query_param("crop", crop))
            .and(query_param("bbox", bbox))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(body))
            .mount(&local)
            .await;
    }
    Mock::given(path("/clips/review/thumb-portail-xyz.webp"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes("scene"))
        .mount(&local)
        .await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(12, 0, 0).unwrap();
    let person = Some(vec!["person".to_owned()]);
    let car = Some(vec!["car".to_owned(), "person".to_owned()]);
    for (image, labels, want) in [
        ("zoom", &person, Some("zoom")),
        ("full", &person, Some("full")),
        ("boxed", &person, Some("boxed")),
        ("scene", &person, Some("scene")),
        ("none", &person, None),
        ("zoom", &car, Some("scene")), // la voiture, plus sûre, n'a pas d'image : repli
    ] {
        let (store, _dir) = store().await;
        store.save_rule(&Rule { id: 1, image: image.into(), labels: labels.clone(), ..Rule::default() }).await.unwrap();
        for (kind, summary) in [(ReviewMsgKind::New, false), (ReviewMsgKind::Genai, true)] {
            let mut msg = alert_msg(kind, summary);
            msg.after.data.detections = vec!["ev1".into(), "ev2".into()];
            let n = decide(&conn, &store, &msg, 10.0, now).await.unwrap();
            assert_eq!(n.image.as_deref(), want.map(str::as_bytes), "{image}, résumé : {summary}");
        }
    }
}

#[tokio::test]
async fn notifies_once_then_updates_with_genai() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("GET"))
        .and(path("/clips/review/thumb-portail-xyz.webp"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![1u8, 2, 3]))
        .mount(&local)
        .await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await; // base neuve : seule la règle par défaut (alertes)
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(12, 0, 0).unwrap();

    let n = decide(&conn, &store, &alert_msg(ReviewMsgKind::New, false), 10.0, now).await.unwrap();
    assert!(!n.update_only);
    assert_eq!(n.image.as_deref(), Some(&[1u8, 2, 3][..]));
    assert_eq!(n.title, "portail : personne");
    assert_eq!(n.deep_link, "frigate://review/1/1718000000.5-xyz");

    let again = decide(&conn, &store, &alert_msg(ReviewMsgKind::End, false), 11.0, now).await;
    assert!(again.is_none(), "doublon");

    let genai = decide(&conn, &store, &alert_msg(ReviewMsgKind::Genai, true), 12.0, now).await.unwrap();
    assert!(genai.update_only);
    assert_eq!(genai.android_id, n.android_id);
    assert_eq!(genai.title, "Livreur au portail");

    let genai_again = decide(&conn, &store, &alert_msg(ReviewMsgKind::Genai, true), 13.0, now).await;
    assert!(genai_again.is_none());

    // Snooze local : rien pour cette caméra.
    store.snooze(1, "portail", 1000.0).await.unwrap();
    let mut other = alert_msg(ReviewMsgKind::New, false);
    other.after.id = "autre".into();
    assert!(decide(&conn, &store, &other, 14.0, now).await.is_none());

    // Silence listé tant qu'il court, puis levé : les alertes reviennent.
    assert_eq!(store.snoozes(14.0).await.unwrap(), [(1, "portail".to_owned(), 1000.0)]);
    assert!(store.snoozes(1000.0).await.unwrap().is_empty());
    store.unsnooze(1, "portail").await.unwrap();
    other.after.id = "encore".into();
    assert!(decide(&conn, &store, &other, 15.0, now).await.is_some());
}

#[tokio::test]
async fn min_score_queries_events() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("GET"))
        .and(path("/api/events/ev1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(
            serde_json::json!({"id": "ev1", "label": "person", "camera": "portail", "data": {"score": 0.62}}),
        ))
        .mount(&local)
        .await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    let now = chrono::NaiveDate::from_ymd_opt(2026, 12, 14).unwrap().and_hms_opt(12, 0, 0).unwrap();

    // id 1 : la règle par défaut créée par la migration.
    store.save_rule(&Rule { id: 1, min_score: 0.8, ..Rule::default() }).await.unwrap();
    assert!(decide(&conn, &store, &alert_msg(ReviewMsgKind::New, false), 1.0, now).await.is_none());
    store.save_rule(&Rule { id: 1, min_score: 0.6, ..Rule::default() }).await.unwrap();
    assert!(decide(&conn, &store, &alert_msg(ReviewMsgKind::New, false), 2.0, now).await.is_some());
}

#[tokio::test]
async fn proxy_enforces_token_method_and_paths() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("GET"))
        .and(path("/vod/event/ev1/master.m3u8"))
        .and(header("range", "bytes=0-9"))
        .respond_with(
            ResponseTemplate::new(206)
                .insert_header("content-type", "application/vnd.apple.mpegurl")
                .set_body_string("#EXTM3U"),
        )
        .mount(&local)
        .await;
    let conn = Arc::new(ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap());
    let servers = Servers::default();
    servers.write().unwrap().insert(1, conn);
    let proxy = MediaProxy::start(servers).await.unwrap();
    let tls = crate::tls::client_config(None, None).unwrap();
    let http = reqwest::Client::builder().tls_backend_preconfigured(tls).no_proxy().build().unwrap();

    let ok = http.get(proxy.url(1, "/vod/event/ev1/master.m3u8")).header("range", "bytes=0-9").send().await.unwrap();
    assert_eq!(ok.status(), 206);
    assert_eq!(ok.text().await.unwrap(), "#EXTM3U");

    let bad_token = format!("http://127.0.0.1:{}/{}/1/vod/event/ev1/master.m3u8", proxy.port, "0".repeat(64));
    assert_eq!(http.get(bad_token).send().await.unwrap().status(), 404);
    assert_eq!(http.post(proxy.url(1, "/api/version")).send().await.unwrap().status(), 405);
    assert_eq!(http.get(proxy.url(1, "/login")).send().await.unwrap().status(), 403);
    assert_eq!(http.get(proxy.url(9, "/api/version")).send().await.unwrap().status(), 404);
    // Requêtes brutes : un client HTTP normaliserait ces chemins avant l'envoi.
    for evil in ["/api/%2e%2e/x", "/api/../login", "/api/%2E%2E/%2e%2e/etc"] {
        assert_eq!(raw_get(proxy.port, &proxy.url(1, evil)).await, "400", "{evil}");
    }
}

async fn raw_get(port: u16, url: &str) -> String {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let path = url.splitn(4, '/').nth(3).unwrap();
    let mut s = tokio::net::TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    s.write_all(format!("GET /{path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").as_bytes()).await.unwrap();
    let mut out = String::new();
    s.read_to_string(&mut out).await.unwrap();
    out.split(' ').nth(1).unwrap_or_default().to_owned()
}

#[tokio::test]
async fn first_catch_up_does_not_replay_history() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    struct Panic;
    impl crate::realtime::Sink for Panic {
        fn notify(&self, _: notify::NotificationRequest) {
            panic!("aucune notification attendue")
        }
        fn auth_required(&self, _: i64, _: bool) {}
    }
    crate::realtime::catch_up(&conn, &store, &Panic, &mut Default::default()).await.unwrap();
    assert!(store.poll_cursor(1).await.unwrap().is_some());
}

#[tokio::test]
async fn websocket_frame_from_frigate_becomes_notification() {
    use futures_util::{SinkExt, StreamExt};
    use std::sync::Mutex;
    use tokio_tungstenite::tungstenite::Message as WsMsg;

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let seen_origin = Arc::new(Mutex::new(None::<bool>));
    let seen = seen_origin.clone();
    tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let cb = |req: &tokio_tungstenite::tungstenite::handshake::server::Request, resp| {
            *seen.lock().unwrap() = Some(req.headers().contains_key("origin"));
            Ok(resp)
        };
        let mut ws = tokio_tungstenite::accept_hdr_async(tcp, cb).await.unwrap();
        // Trame au format exact de Frigate : payload JSON encodé dans une chaîne.
        let review = serde_json::json!({
            "type": "new", "before": {},
            "after": { "id": "r1", "camera": "garage", "start_time": 1.0, "severity": "alert",
                       "thumb_path": "", "data": { "objects": ["car"], "zones": [] } }
        });
        let frame = serde_json::json!({ "topic": "reviews", "payload": review.to_string() });
        ws.send(WsMsg::Text(serde_json::json!({"topic": "stats", "payload": "{}"}).to_string().into())).await.unwrap();
        ws.send(WsMsg::Text(frame.to_string().into())).await.unwrap();
        let _ = ws.next().await;
    });

    let conn = ServerConn::build(&settings(Some(format!("http://127.0.0.1:{port}")), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    let (store, _dir) = store().await;
    store.save_rule(&Rule::default()).await.unwrap();

    struct Collect(Mutex<Vec<notify::NotificationRequest>>);
    impl crate::realtime::Sink for Collect {
        fn notify(&self, n: notify::NotificationRequest) {
            self.0.lock().unwrap().push(n);
        }
        fn auth_required(&self, _: i64, _: bool) {}
    }
    let sink = Collect(Mutex::new(Vec::new()));

    let mut ws = conn.websocket("/ws").await.unwrap();
    for _ in 0..2 {
        if let Some(Ok(reqwest_websocket::Message::Text(t))) = ws.next().await {
            crate::realtime::on_text(&conn, &store, &sink, &t, &mut Default::default()).await;
        }
    }
    assert_eq!(*seen_origin.lock().unwrap(), Some(false), "aucun en-tête Origin");
    let got = sink.0.lock().unwrap();
    assert_eq!(got.len(), 1, "seul le topic reviews notifie");
    assert_eq!(got[0].title, "garage : voiture");
}

struct NoSink;
impl crate::realtime::Sink for NoSink {
    fn notify(&self, _: notify::NotificationRequest) {}
    fn auth_required(&self, _: i64, _: bool) {}
}

#[tokio::test]
async fn silent_ws_death_resumes_from_last_message() {
    use crate::realtime::{now_ts, run_once};
    use futures_util::SinkExt;
    use std::sync::Mutex;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio_tungstenite::tungstenite::Message as WsMsg;

    // Faux Frigate : HTTP pour /api/version, WebSocket qui envoie un message puis se tait.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let sent_at = Arc::new(Mutex::new(0.0));
    let sent = sent_at.clone();
    tokio::spawn(async move {
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 4096];
            let head = loop {
                let n = tcp.peek(&mut buf).await.unwrap();
                let h = String::from_utf8_lossy(&buf[..n]).to_ascii_lowercase();
                if h.contains("\r\n\r\n") {
                    break h;
                }
            };
            if head.contains("upgrade: websocket") {
                let sent = sent.clone();
                tokio::spawn(async move {
                    let mut ws = tokio_tungstenite::accept_async(tcp).await.unwrap();
                    ws.send(WsMsg::Text(r#"{"topic":"stats","payload":"{}"}"#.into())).await.unwrap();
                    *sent.lock().unwrap() = now_ts();
                    tokio::time::sleep(std::time::Duration::from_secs(5)).await; // mort silencieuse
                });
            } else {
                let _ = tcp.read(&mut buf).await;
                let resp = "HTTP/1.1 200 OK\r\ncontent-length: 6\r\nconnection: close\r\n\r\n0.19.0";
                tcp.write_all(resp.as_bytes()).await.unwrap();
            }
        }
    });

    let conn = ServerConn::build(&settings(Some(format!("http://127.0.0.1:{port}")), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    let (_tx, mut wake) = tokio::sync::watch::channel(0u64);

    let (_pace, mut pace) = tokio::sync::watch::channel(Default::default());
    let result = run_once(&conn, &store, &NoSink, &mut wake, &mut pace, &mut Default::default()).await;
    assert!(matches!(result, Err(Error::Offline)), "coupure détectée");
    assert_eq!(conn.watch_status().state, crate::realtime::WatchState::Connected, "état connecté pendant le WebSocket");
    let sent = *sent_at.lock().unwrap();
    let cursor = store.poll_cursor(1).await.unwrap().unwrap();
    assert!(now_ts() - sent >= 0.9, "la coupure est détectée après le délai d'inactivité");
    assert!((cursor - sent).abs() < 0.3, "reprise au dernier message, pas à la détection");
}

#[tokio::test]
async fn removed_or_edited_server_is_no_longer_watched() {
    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[0u8; 32]).await.unwrap();
    let server = |id| ServerSettings {
        id,
        remote_url: Some("https://127.0.0.1:1".into()),
        ..settings(None, None, AuthKind::None)
    };
    let pause = || tokio::time::sleep(std::time::Duration::from_millis(50));
    core.register_server(&server(1), &ServerSecrets::default()).unwrap();
    core.register_server(&server(2), &ServerSecrets::default()).unwrap();
    core.start_watchers(Arc::new(NoSink));
    assert_eq!(core.watchers.lock().unwrap().len(), 2);

    // Modification : l'ancienne connexion n'est plus tenue par personne.
    let old = Arc::downgrade(&core.conn(1).unwrap());
    core.register_server(&server(1), &ServerSecrets::default()).unwrap();
    pause().await;
    assert!(old.upgrade().is_none(), "l'ancienne connexion est encore surveillée");

    // Suppression.
    let gone = Arc::downgrade(&core.conn(2).unwrap());
    core.unregister_server(2);
    pause().await;
    assert!(gone.upgrade().is_none(), "le serveur supprimé est encore surveillé");
    assert_eq!(core.watchers.lock().unwrap().len(), 1);

    // Après un arrêt explicite, un ajout ne relance rien.
    core.stop_watchers();
    core.register_server(&server(3), &ServerSecrets::default()).unwrap();
    assert_eq!(core.watchers.lock().unwrap().len(), 0);
}

/// Faux `/api/review` qui applique les règles de Frigate : `start_time < before`,
/// `end_time > after`, plus récentes d'abord, `limit`.
struct ReviewApi(Vec<serde_json::Value>);
impl wiremock::Respond for ReviewApi {
    fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
        let q: std::collections::HashMap<_, _> = req.url.query_pairs().into_owned().collect();
        let num = |k: &str, d: f64| q.get(k).map_or(d, |v| v.parse().unwrap());
        let (after, before, limit) = (num("after", 0.0), num("before", f64::MAX), num("limit", 1e9) as usize);
        let mut page: Vec<_> = self
            .0
            .iter()
            .filter(|r| r["start_time"].as_f64().unwrap() < before && r["end_time"].as_f64().unwrap() > after)
            .cloned()
            .collect();
        page.sort_by(|a, b| b["start_time"].as_f64().unwrap().total_cmp(&a["start_time"].as_f64().unwrap()));
        page.truncate(limit);
        ResponseTemplate::new(200).set_body_json(page)
    }
}

#[tokio::test]
async fn catch_up_reads_past_the_first_hundred_reviews() {
    use std::sync::Mutex;
    let now = crate::realtime::now_ts();
    // Une alerte ancienne, puis 250 détections plus récentes : l'alerte est hors de la 1re page.
    let mut items = vec![serde_json::json!({
        "id": "alerte", "camera": "portail", "start_time": now - 3000.0, "end_time": now - 2990.0,
        "severity": "alert", "thumb_path": "", "data": { "objects": ["person"] }
    })];
    for i in 0..250 {
        let t = now - 2900.0 + f64::from(i) * 10.0;
        items.push(serde_json::json!({
            "id": format!("d{i}"), "camera": "rue", "start_time": t, "end_time": t + 5.0,
            "severity": "detection", "thumb_path": "", "data": { "objects": ["car"] }
        }));
    }
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("GET")).and(path("/api/review")).respond_with(ReviewApi(items)).mount(&local).await;

    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    store.save_rule(&Rule { severity: "any".into(), ..Rule::default() }).await.unwrap();
    store.set_poll_cursor(1, now - 3600.0).await.unwrap();

    struct Collect(std::sync::Mutex<Vec<String>>);
    impl crate::realtime::Sink for Collect {
        fn notify(&self, n: notify::NotificationRequest) {
            self.0.lock().unwrap().push(n.review_id);
        }
        fn auth_required(&self, _: i64, _: bool) {}
    }
    let sink = Collect(Mutex::new(Vec::new()));
    crate::realtime::catch_up(&conn, &store, &sink, &mut Default::default()).await.unwrap();

    let got = sink.0.lock().unwrap().clone();
    assert_eq!(got.len(), 251, "toutes les reviews sont rattrapées");
    assert_eq!(got[0], "alerte", "dans l'ordre chronologique");
    let pages = local.received_requests().await.unwrap().iter().filter(|r| r.url.path() == "/api/review").count();
    assert_eq!(pages, 3, "3 pages de 100");
}

#[tokio::test]
async fn watcher_stops_when_core_is_gone() {
    let conn = Arc::new(
        ServerConn::build(&settings(None, Some("https://127.0.0.1:1".into()), AuthKind::None), &secrets()).unwrap(),
    );
    let (store, _dir) = store().await;
    let (tx, rx) = tokio::sync::watch::channel(0u64);
    drop(tx); // le Core a disparu
    let run = crate::realtime::watch(conn, store, Arc::new(NoSink), rx, tokio::sync::watch::channel(Default::default()).1);
    let done = tokio::time::timeout(std::time::Duration::from_secs(3), run).await;
    assert!(done.is_ok(), "la surveillance doit s'arrêter, pas boucler");
}

#[tokio::test]
async fn watch_status_reports_failure_then_stopped() {
    use crate::realtime::WatchState;
    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[7u8; 32]).await.unwrap();
    let mut s = settings(None, Some("https://127.0.0.1:1".into()), AuthKind::None);
    s.id = core.store.save_server(&s).await.unwrap();
    core.register_server(&s, &secrets()).unwrap();
    let conn = core.conn(s.id).unwrap();
    assert_eq!(conn.watch_status().state, WatchState::Stopped);

    core.start_watchers(Arc::new(NoSink));
    let mut state = conn.watch_status().state;
    for _ in 0..50 {
        if matches!(state, WatchState::Failed(_)) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        state = conn.watch_status().state;
    }
    assert!(matches!(&state, WatchState::Failed(m) if !m.is_empty()), "{state:?}");

    core.stop_watchers();
    assert_eq!(conn.watch_status().state, WatchState::Stopped);
}

#[tokio::test]
async fn dropping_core_stops_its_watchers() {
    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[0u8; 32]).await.unwrap();
    let server = ServerSettings { remote_url: Some("https://127.0.0.1:1".into()), ..settings(None, None, AuthKind::None) };
    core.register_server(&server, &ServerSecrets::default()).unwrap();
    let sink: Arc<dyn crate::realtime::Sink> = Arc::new(NoSink);
    core.start_watchers(sink.clone());
    assert!(Arc::strong_count(&sink) > 1);
    let conn = Arc::downgrade(&core.conn(1).unwrap());
    let port = core.proxy.port;
    // Une connexion ouverte au proxy, comme un lecteur en cours de lecture.
    let open = tokio::net::TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(20)).await;

    drop(core);
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    assert_eq!(Arc::strong_count(&sink), 1, "plus aucune surveillance après la libération");
    assert!(conn.upgrade().is_none(), "plus personne ne garde la connexion au serveur");
    assert!(tokio::net::TcpStream::connect(("127.0.0.1", port)).await.is_err(), "le port est fermé");
    let mut buf = [0u8; 1];
    let read = tokio::io::AsyncReadExt::read(&mut { open }, &mut buf).await;
    assert!(matches!(read, Ok(0) | Err(_)), "la connexion en cours est fermée");
}

#[tokio::test]
async fn server_settings_round_trip() {
    let (store, _dir) = store().await;
    let mut s = settings(Some("https://192.168.1.10:8971".into()), Some("https://f.tld".into()), AuthKind::Frigate);
    s.id = 0;
    s.local_tls_pin = Some("ab".repeat(32));
    let id = store.save_server(&s).await.unwrap();
    s.name = "renommé".into();
    s.id = id;
    assert_eq!(store.save_server(&s).await.unwrap(), id, "mise à jour, pas de doublon");
    let all = store.servers().await.unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(all[0].name, "renommé");
    assert_eq!(all[0].auth_kind, AuthKind::Frigate);
    assert_eq!(all[0].local_tls_pin.as_deref(), Some("ab".repeat(32).as_str()));
}

#[tokio::test]
async fn new_server_does_not_inherit_a_deleted_one() {
    let (store, _dir) = store().await;
    let mut s = settings(None, Some("https://f.tld".into()), AuthKind::None);
    s.id = 0;
    let old = store.save_server(&s).await.unwrap();
    store.set_poll_cursor(old, 1.0).await.unwrap();
    store.snooze(old, "portail", f64::MAX).await.unwrap();
    store.mark_notified(old, "r1", "a", "", 10.0).await.unwrap();

    store.delete_server(old).await.unwrap();
    let new = store.save_server(&s).await.unwrap();
    assert_eq!(new, old, "SQLite réutilise l'identifiant libéré");

    assert!(store.poll_cursor(new).await.unwrap().is_none(), "pas de vieux point de reprise");
    assert!(!store.is_snoozed(new, "portail", 100.0).await.unwrap(), "pas de vieux snooze");
    assert!(store.mark_notified(new, "r1", "a", "", 20.0).await.unwrap(), "pas de vieil historique");
}

#[tokio::test]
async fn expired_session_triggers_a_single_login() {
    let local = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/login"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("set-cookie", "frigate_token=jwt; Path=/; HttpOnly")
                .set_delay(std::time::Duration::from_millis(100)),
        )
        .expect(1)
        .mount(&local)
        .await;
    Mock::given(method("GET"))
        .and(header("cookie", "frigate_token=jwt"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({})))
        .with_priority(1)
        .mount(&local)
        .await;
    Mock::given(method("GET")).respond_with(ResponseTemplate::new(401)).with_priority(10).mount(&local).await;

    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::Frigate), &secrets()).unwrap();
    conn.set_route(Route::Local);
    // Une grille de 12 caméras qui charge ses vignettes en même temps.
    let paths: Vec<String> = (0..12).map(|i| format!("/api/cam{i}/latest.webp")).collect();
    let loads = paths.iter().map(|p| conn.get_json::<serde_json::Value>(p));
    for r in futures_util::future::join_all(loads).await {
        r.unwrap();
    }
    // `expect(1)` est vérifié à la destruction du MockServer.
}

/// Faux Frigate en HTTPS avec un certificat auto-signé, comme le port 8971.
/// Renvoie le port et l'empreinte SHA-256 du certificat.
async fn self_signed_frigate() -> (u16, String) {
    use sha2::Digest;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let ck = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
    let der = ck.cert.der().clone();
    let key = rustls_pki_types::PrivateKeyDer::Pkcs8(ck.signing_key.serialize_der().into());
    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let cfg = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![der.clone()], key)
        .unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(cfg));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        loop {
            let (tcp, _) = listener.accept().await.unwrap();
            let acceptor = acceptor.clone();
            tokio::spawn(async move {
                let Ok(mut tls) = acceptor.accept(tcp).await else { return };
                let mut buf = [0u8; 2048];
                let _ = tls.read(&mut buf).await;
                let resp = "HTTP/1.1 200 OK\r\ncontent-length: 6\r\nconnection: close\r\n\r\n0.19.0";
                let _ = tls.write_all(resp.as_bytes()).await;
                let _ = tls.shutdown().await;
            });
        }
    });
    (port, hex::encode(sha2::Sha256::digest(der.as_ref())))
}

#[tokio::test]
async fn local_tls_pin_accepts_only_the_pinned_certificate() {
    let (port, fingerprint) = self_signed_frigate().await;
    let url = format!("https://127.0.0.1:{port}");
    let conn_with = |pin: Option<String>| {
        let mut s = settings(Some(url.clone()), None, AuthKind::None);
        s.local_tls_pin = pin;
        ServerConn::new(&s, &ServerSecrets::default()).unwrap()
    };

    // L'empreinte affichée à l'utilisateur est bien celle du certificat.
    assert_eq!(crate::net::fetch_tls_fingerprint(&url).await.unwrap(), fingerprint);
    let untrusted = crate::net::untrusted_fingerprint;
    assert_eq!(untrusted(&url, None).await.unwrap().as_ref(), Some(&fingerprint), "auto-signé : à faire accepter");
    assert_eq!(untrusted(&url, Some(&fingerprint)).await.unwrap(), None, "déjà accepté");
    assert_eq!(untrusted(&url, Some(&"00".repeat(32))).await.unwrap().as_ref(), Some(&fingerprint), "certificat changé");
    assert_eq!(untrusted("https://127.0.0.1:1", None).await.unwrap(), None, "injoignable : rien à demander");

    assert_eq!(conn_with(Some(fingerprint.clone())).probe().await.unwrap(), Route::Local, "bonne empreinte");
    assert!(conn_with(Some("00".repeat(32))).probe().await.is_err(), "mauvaise empreinte refusée");
    assert!(conn_with(None).probe().await.is_err(), "auto-signé refusé sans empreinte");
}

#[tokio::test]
async fn saved_server_survives_restart_with_encrypted_secrets() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("c.db");
    let key = [9u8; 32];
    let mut s = settings(None, Some("https://f.tld".into()), AuthKind::Frigate);
    s.id = 0;
    let sec = ServerSecrets { password: Some("secret-tres-long".into()), ..secrets() };

    let id = {
        let core = crate::Core::open(&db, &key).await.unwrap();
        let mut bad = s.clone();
        bad.remote_url = Some("http://f.tld".into());
        assert!(core.save_server(&bad, Some(sec.clone())).await.is_err(), "validé avant écriture");
        assert!(core.servers().await.unwrap().is_empty());
        let id = core.save_server(&s, Some(sec.clone())).await.unwrap();
        // Modifier le nom sans renvoyer les secrets les conserve.
        let renamed = ServerSettings { id, name: "renommé".into(), ..s.clone() };
        core.save_server(&renamed, None).await.unwrap();
        core.set_sso_cookies(id, "p_session=abc").await.unwrap();
        id
    };
    let raw = std::fs::read(&db).unwrap();
    for plain in [&b"secret-tres-long"[..], b"jeton", b"p_session"] {
        assert!(!raw.windows(plain.len()).any(|w| w == plain), "secret en clair dans la base");
    }

    let core = crate::Core::open(&db, &key).await.unwrap();
    assert!(core.conn(id).is_ok(), "serveur réactivé au démarrage");
    let back = core.secrets(id).await.unwrap();
    assert_eq!(back.password.as_deref(), Some("secret-tres-long"));
    assert_eq!(back.sso_cookies.as_deref(), Some("p_session=abc"));
    assert_eq!(core.servers().await.unwrap()[0].name, "renommé");
    drop(core);

    // Clé perdue (restauration sur un autre téléphone) : serveur à reconfigurer, pas de crash.
    let core = crate::Core::open(&db, &[1u8; 32]).await.unwrap();
    assert!(core.conn(id).is_err());
    assert_eq!(core.servers().await.unwrap().len(), 1);

    core.delete_server(id).await.unwrap();
    assert!(core.store.load_secrets(id).await.unwrap().is_none(), "secrets supprimés avec le serveur");
}

#[tokio::test]
async fn rules_round_trip_and_delete() {
    let (store, _dir) = store().await;
    let all = store.all_rules().await.unwrap();
    assert_eq!(all.len(), 1, "règle par défaut");
    let rule = Rule {
        camera: Some("portail".into()),
        labels: Some(vec!["person".into(), "car".into()]),
        quiet_from: Some("22:00".into()),
        quiet_to: Some("07:00".into()),
        days_mask: 0b001_1111,
        min_score: 0.7,
        ..Rule::default()
    };
    let id = store.save_rule(&rule).await.unwrap();
    let saved = store.all_rules().await.unwrap().into_iter().find(|r| r.id == id).unwrap();
    assert_eq!(saved.labels, rule.labels);
    assert_eq!(saved.quiet_to.as_deref(), Some("07:00"));
    assert_eq!(saved.days_mask, 0b001_1111);
    assert!(saved.enabled);

    // Désactivée : gardée, mais plus utilisée pour notifier.
    store.save_rule(&Rule { id, enabled: false, ..saved }).await.unwrap();
    assert!(!store.all_rules().await.unwrap().into_iter().find(|r| r.id == id).unwrap().enabled);
    assert!(store.rules_for(1).await.unwrap().iter().all(|r| r.id != id));

    assert!(store.save_rule(&Rule { days_mask: 0, ..Rule::default() }).await.is_err(), "validée avant écriture");
    store.delete_rule(id).await.unwrap();
    assert_eq!(store.all_rules().await.unwrap().len(), 1);
}

#[tokio::test]
async fn commands_keep_their_order_on_one_socket_and_reconnect() {
    use futures_util::StreamExt;
    use tokio_tungstenite::tungstenite::Message as WsMsg;

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<(usize, String)>();
    tokio::spawn(async move {
        let mut next = 0usize;
        loop {
            let n = next;
            next += 1;
            let (tcp, _) = listener.accept().await.unwrap();
            let mut ws = tokio_tungstenite::accept_async(tcp).await.unwrap();
            let tx = tx.clone();
            tokio::spawn(async move {
                // La première connexion se ferme après deux commandes : l'envoi suivant doit se reconnecter.
                let mut count = 0;
                loop {
                    let Some(Ok(WsMsg::Text(t))) = ws.next().await else {
                        let _ = tx.send((n, "fermée".into()));
                        return;
                    };
                    tx.send((n, t.to_string())).unwrap();
                    count += 1;
                    if n == 0 && count == 2 {
                        let _ = ws.close(None).await;
                        return;
                    }
                }
            });
        }
    });

    let conn = ServerConn::build(&settings(Some(format!("http://127.0.0.1:{port}")), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    conn.ws_send("porte/ptz", "MOVE_LEFT").await.unwrap();
    conn.ws_send("porte/ptz", "STOP").await.unwrap();
    let first: Vec<_> = vec![rx.recv().await.unwrap(), rx.recv().await.unwrap()];
    assert!(first.iter().all(|(n, _)| *n == 0), "une seule connexion pour les commandes successives");
    assert_eq!(first[0].1, r#"{"topic":"porte/ptz","payload":"MOVE_LEFT"}"#);
    assert!(first[1].1.contains("STOP"));

    // Laisse le temps à la fermeture d'arriver côté client.
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    let mut sent = false;
    for _ in 0..2 {
        // Le premier envoi peut encore « réussir » dans le tampon avant de voir la fermeture.
        if conn.ws_send("jardin/detect/set", "OFF").await.is_ok() {
            sent = true;
        }
        if let Ok(Some((n, t))) = tokio::time::timeout(std::time::Duration::from_millis(500), rx.recv()).await {
            assert_eq!(n, 1, "nouvelle connexion après fermeture");
            assert!(t.contains("jardin/detect/set"));
            let end = tokio::time::timeout(std::time::Duration::from_secs(2), rx.recv()).await;
            assert_eq!(end.expect("fermée après un silence").unwrap(), (1, "fermée".to_owned()));
            return;
        }
    }
    panic!("commande jamais reçue après reconnexion (envoyée : {sent})");
}

/// Téléphone en veille : plus de WebSocket, une lecture par demande, chaque alerte une seule fois, puis retour au direct.
#[tokio::test]
async fn polling_replaces_the_socket_until_the_phone_wakes() {
    use std::sync::Mutex;
    struct Collect(Mutex<Vec<String>>);
    impl crate::realtime::Sink for Collect {
        fn notify(&self, n: notify::NotificationRequest) {
            self.0.lock().unwrap().push(n.review_id);
        }
        fn auth_required(&self, _: i64, _: bool) {}
    }
    let local = MockServer::start().await;
    version_ok(&local).await;
    let review = |id: &str| {
        let t = crate::realtime::now_ts() - 5.0;
        serde_json::json!({"id": id, "camera": "rue", "start_time": t, "end_time": null, "severity": "alert", "thumb_path": "", "data": {"objects": ["person"]}})
    };
    Mock::given(path("/api/review")).respond_with(ResponseTemplate::new(200).set_body_json([review("a")])).up_to_n_times(2).mount(&local).await;
    Mock::given(path("/api/review"))
        .respond_with(ResponseTemplate::new(200).set_body_json([review("a"), review("b")]))
        .mount(&local)
        .await;
    let count = |p: &'static str| {
        let local = &local;
        async move { local.received_requests().await.unwrap().iter().filter(|r| r.url.path() == p).count() }
    };
    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[7u8; 32]).await.unwrap();
    let conn = Arc::new(ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap());
    core.servers.write().unwrap().insert(1, conn);
    core.store.set_poll_cursor(1, crate::realtime::now_ts()).await.unwrap();
    core.set_polling(true);
    let sink = Arc::new(Collect(Mutex::new(Vec::new())));
    core.start_watchers(sink.clone());

    for _ in 0..3 {
        core.poll().await; // rend la main une fois la lecture faite
    }
    assert_eq!(*sink.0.lock().unwrap(), ["a", "b"]);
    let read = count("/api/review").await;
    assert!((3..=4).contains(&read), "{read} lectures");
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    assert_eq!(count("/api/review").await, read, "rien entre deux demandes");
    assert_eq!(count("/ws").await, 0, "pas de connexion permanente");

    core.set_polling(false);
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    assert_eq!(count("/ws").await, 1, "direct rétabli au réveil");
}

#[tokio::test]
async fn write_json_posts_body_and_reports_forbidden() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/reviews/viewed"))
        .and(body_json(serde_json::json!({ "ids": ["r1"], "reviewed": true })))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({ "success": true })))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/reviews/delete"))
        .respond_with(ResponseTemplate::new(403).set_body_json(serde_json::json!({ "success": false })))
        .mount(&server)
        .await;
    let conn = ServerConn::build(&settings(Some(server.uri()), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    conn.write_json(reqwest::Method::POST, "/api/reviews/viewed", &serde_json::json!({ "ids": ["r1"], "reviewed": true }))
        .await
        .unwrap();
    let err = conn
        .write_json(reqwest::Method::POST, "/api/reviews/delete", &serde_json::json!({ "ids": ["r1"] }))
        .await
        .unwrap_err();
    assert!(matches!(err, Error::Http(403)), "{err:?}");
}

#[tokio::test]
async fn classification_wizard_creates_files_and_trains_state_model() {
    use crate::classify::{create_model, ModelKind, NewModel};
    let server = MockServer::start().await;
    let ok = || ResponseTemplate::new(200).set_body_json(serde_json::json!({ "success": true }));
    Mock::given(method("PUT"))
        .and(path("/api/config/set"))
        .and(body_json(serde_json::json!({
            "requires_restart": 0,
            "update_topic": "config/classification/custom/porte",
            "config_data": { "classification": { "custom": { "porte": {
                "enabled": true, "name": "porte", "threshold": 0.8,
                "state_config": { "cameras": { "allee": { "crop": [0.1, 0.1, 0.5, 0.5] } }, "motion": true }
            } } } }
        })))
        .respond_with(ok())
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/classification/porte/dataset/categorize"))
        .respond_with(ok())
        .expect(2)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/classification/porte/train"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!(["a.webp", "b.webp", "c.webp"])))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/classification/porte/train/delete"))
        .and(body_json(serde_json::json!({ "ids": ["c.webp"] })))
        .respond_with(ok())
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/classification/porte/train"))
        .respond_with(ok())
        .expect(1)
        .mount(&server)
        .await;
    let conn = ServerConn::build(&settings(Some(server.uri()), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    let model = NewModel {
        name: "porte".into(),
        kind: ModelKind::State { cameras: vec![("allee".into(), [0.1, 0.1, 0.5, 0.5])] },
        classes: vec!["ouverte".into(), "fermée".into()],
    };
    let assigned = [("a.webp".to_string(), "ouverte".to_string()), ("b.webp".to_string(), "fermée".to_string())];
    assert!(create_model(&conn, &model, &assigned).await.unwrap());
    // Une classe inconnue est refusée avant tout appel.
    let bad = [("a.webp".to_string(), "none".to_string())];
    assert!(create_model(&conn, &model, &bad).await.is_err());
}

#[tokio::test]
async fn config_save_sends_yaml_and_reports_frigate_message() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/config/save"))
        .and(wiremock::matchers::query_param("save_option", "saveonly"))
        .and(wiremock::matchers::body_string("mqtt:\n  enabled: false\n"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({ "success": true })))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/config/save"))
        .and(wiremock::matchers::query_param("save_option", "restart"))
        .respond_with(
            ResponseTemplate::new(400)
                .set_body_json(serde_json::json!({ "success": false, "message": "Line 3: cameras - Field required" })),
        )
        .mount(&server)
        .await;
    let conn = ServerConn::build(&settings(Some(server.uri()), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    conn.save_config("mqtt:\n  enabled: false\n", false).await.unwrap();
    let err = conn.save_config("x", true).await.unwrap_err();
    assert!(matches!(&err, Error::Rejected(m) if m == "Line 3: cameras - Field required"), "{err:?}");
}

#[tokio::test]
async fn offline_alert_skips_disabled_cameras() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("GET"))
        .and(path("/api/config"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!({
            "cameras": { "cour": {}, "garage": { "enabled": false } }
        })))
        .mount(&local)
        .await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let (store, _dir) = store().await;
    struct Collect(std::sync::Mutex<Vec<String>>);
    impl crate::realtime::Sink for Collect {
        fn notify(&self, _: notify::NotificationRequest) {}
        fn auth_required(&self, _: i64, _: bool) {}
        fn camera_offline(&self, _: i64, camera: &str, _: &str) {
            self.0.lock().unwrap().push(camera.to_owned());
        }
    }
    let sink = Collect(std::sync::Mutex::new(Vec::new()));
    let mut offline = Default::default();
    for fps in [5, 0] {
        let stats = serde_json::json!({
            "cameras": { "cour": { "camera_fps": fps }, "garage": { "camera_fps": fps } },
            "service": { "uptime": 3600 }
        });
        let frame = serde_json::json!({ "topic": "stats", "payload": stats.to_string() }).to_string();
        crate::realtime::on_text(&conn, &store, &sink, &frame, &mut offline).await;
    }
    assert_eq!(*sink.0.lock().unwrap(), ["cour"]);
}

#[tokio::test]
async fn slow_write_is_not_sent_twice() {
    let local = MockServer::start().await;
    version_ok(&local).await;
    Mock::given(method("POST"))
        .and(path("/api/config/save"))
        .respond_with(ResponseTemplate::new(200).set_delay(std::time::Duration::from_secs(2)))
        .mount(&local)
        .await;
    let conn = ServerConn::build(&settings(Some(local.uri()), None, AuthKind::None), &secrets()).unwrap();
    let body = serde_json::json!({});
    let r = conn
        .write_json_within(reqwest::Method::POST, "/api/config/save", &body, std::time::Duration::from_millis(300))
        .await;
    assert!(r.is_err());
    let posts = local.received_requests().await.unwrap().iter().filter(|r| r.method.as_str() == "POST").count();
    assert_eq!(posts, 1, "écriture expirée renvoyée");
}

#[tokio::test]
async fn sso_session_is_verified_before_being_kept() {
    let remote = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/api/version"))
        .and(header("cookie", "p_session=ok"))
        .respond_with(ResponseTemplate::new(200).set_body_string("0.19.0"))
        .with_priority(1)
        .mount(&remote)
        .await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(302).insert_header("location", "https://auth.tld/login"))
        .with_priority(10)
        .mount(&remote)
        .await;
    let conn = ServerConn::build(&settings(None, Some(remote.uri()), AuthKind::None), &secrets()).unwrap();
    assert!(matches!(conn.verify_sso("csrf=1").await, Err(Error::AuthRequired)), "cookie d'avant connexion");
    assert!(matches!(conn.verify_sso("a=1\nb").await, Err(Error::AuthRequired)), "en-tête invalide");
    conn.verify_sso("p_session=ok").await.unwrap();
    // Vérifier ne garde rien : la session n'est pas encore dans le magasin.
    assert!(matches!(conn.probe().await, Err(Error::AuthRequired)));

    // Frigate derrière Pangolin répond lui-même 401 (JSON) : la session Pangolin est bonne.
    let frigate = MockServer::start().await;
    Mock::given(method("GET")).respond_with(ResponseTemplate::new(401)).mount(&frigate).await;
    let conn = ServerConn::build(&settings(None, Some(frigate.uri()), AuthKind::None), &secrets()).unwrap();
    conn.verify_sso("p_session=ok").await.unwrap();
}

#[tokio::test]
async fn reads_bypass_frigate_api_cache() {
    // nginx de Frigate garde l'API 5 s en cache ; sans l'en-tête, une review marquée vue resterait « non vue ».
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/api/review"))
        .and(header("x-cache-bypass", "1"))
        .respond_with(ResponseTemplate::new(200).set_body_json(serde_json::json!([])))
        .expect(1)
        .mount(&server)
        .await;
    let conn = ServerConn::build(&settings(Some(server.uri()), None, AuthKind::None), &secrets()).unwrap();
    conn.set_route(Route::Local);
    let list: Vec<serde_json::Value> = conn.get_json("/api/review").await.unwrap();
    assert!(list.is_empty());
}

/// Contre un vrai Frigate (serveur de démo) : la surveillance reçoit une vraie alerte et la notifie, image comprise.
/// `FRIGATE_DEMO=https://127.0.0.1:8971 FRIGATE_DEMO_DIR=<dossier> FRIGATE_DEMO_PIN=<empreinte> cargo test -- --ignored`
#[tokio::test]
#[ignore = "demande un vrai Frigate (FRIGATE_DEMO)"]
async fn real_frigate_alert_becomes_notification() {
    use std::sync::Mutex;
    let url = std::env::var("FRIGATE_DEMO").unwrap();
    let dir = std::env::var("FRIGATE_DEMO_DIR").unwrap();
    let password = std::fs::read_to_string(format!("{dir}/admin.pw")).unwrap().trim().to_owned();
    let mut s = settings(Some(url), None, AuthKind::Frigate);
    s.local_tls_pin = Some(std::env::var("FRIGATE_DEMO_PIN").unwrap());
    let conn = Arc::new(
        ServerConn::build(&s, &ServerSecrets { password: Some(password), ..Default::default() }).unwrap(),
    );
    let (store, _dir) = store().await;
    // `FRIGATE_DEMO_IMAGE=zoom` : la même alerte avec un autre cadrage.
    let image = std::env::var("FRIGATE_DEMO_IMAGE").unwrap_or("scene".into());
    store.save_rule(&Rule { image, ..Rule::default() }).await.unwrap();

    struct Collect(Mutex<Vec<notify::NotificationRequest>>);
    impl crate::realtime::Sink for Collect {
        fn notify(&self, n: notify::NotificationRequest) {
            self.0.lock().unwrap().push(n);
        }
        fn auth_required(&self, _: i64, _: bool) {
            panic!("session refusée");
        }
    }
    let sink = Arc::new(Collect(Mutex::new(Vec::new())));
    let (_wake_tx, wake) = tokio::sync::watch::channel(0u64);
    // `FRIGATE_DEMO_POLL=1` : téléphone en veille, une lecture toutes les 10 s et pas de WebSocket.
    let polling = std::env::var_os("FRIGATE_DEMO_POLL").is_some();
    let (pace_tx, pace) = tokio::sync::watch::channel(crate::realtime::Pace { polling, tick: 0 });
    let task = tokio::spawn(crate::realtime::watch(conn.clone(), store, sink.clone(), wake, pace));
    // Les vidéos de démo tournent en boucle : une nouvelle personne entre au moins toutes les deux minutes.
    for i in 0..180 {
        if i % 10 == 0 {
            pace_tx.send_modify(|p| p.tick += 1);
        }
        if sink.0.lock().unwrap().iter().any(|n| !n.update_only) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
    task.abort();
    // Les trois cadrages, à regarder.
    for (crop, bbox) in [(1, 0), (0, 0), (0, 1)] {
        let list: Vec<crate::model::Event> = conn.get_json("/api/events?limit=1&has_snapshot=1").await.unwrap();
        let p = format!("/api/events/{}/snapshot.jpg?crop={crop}&bbox={bbox}&timestamp=0&height=480&quality=80", list[0].id);
        std::fs::write(format!("{dir}/shot-{crop}{bbox}.jpg"), conn.get_bytes(&p, 2 << 20).await.unwrap()).unwrap();
    }
    let got = sink.0.lock().unwrap();
    let n = got.iter().find(|n| !n.update_only).expect("aucune alerte notifiée en 3 min");
    assert!(["entree", "rue", "jardin"].contains(&n.camera.as_str()), "{}", n.camera);
    assert!(n.title.contains(&n.camera), "{}", n.title);
    assert!(n.deep_link.contains(&n.review_id), "{}", n.deep_link);
    let image = n.image.as_ref().expect("image de l'alerte");
    std::fs::write(format!("{dir}/alerte"), image).unwrap();
    assert!(image.len() > 1000, "image de {} octets", image.len());
    println!("notifié : {} — {} ({} octets d'image)", n.title, n.body, image.len());
}

/// Contre un vrai Frigate : une caméra débranchée pendant la surveillance (de l'extérieur, 70 s après le début) est signalée.
/// Lancer avec `FRIGATE_DEMO_OFFLINE=<caméra>` en plus des variables de `real_frigate_alert_becomes_notification`.
#[tokio::test]
#[ignore = "demande un vrai Frigate dont on fige une caméra"]
async fn real_frigate_camera_offline_is_reported() {
    use std::sync::Mutex;
    let camera = std::env::var("FRIGATE_DEMO_OFFLINE").unwrap();
    let dir = std::env::var("FRIGATE_DEMO_DIR").unwrap();
    let mut s = settings(Some(std::env::var("FRIGATE_DEMO").unwrap()), None, AuthKind::Frigate);
    s.local_tls_pin = Some(std::env::var("FRIGATE_DEMO_PIN").unwrap());
    let password = std::fs::read_to_string(format!("{dir}/admin.pw")).unwrap().trim().to_owned();
    let conn = Arc::new(
        ServerConn::build(&s, &ServerSecrets { password: Some(password), ..Default::default() }).unwrap(),
    );
    let (store, _dir) = store().await;

    struct Offline(Mutex<Vec<String>>);
    impl crate::realtime::Sink for Offline {
        fn notify(&self, _: notify::NotificationRequest) {}
        fn auth_required(&self, _: i64, _: bool) {}
        fn camera_offline(&self, _: i64, camera: &str, _: &str) {
            self.0.lock().unwrap().push(camera.to_owned());
        }
    }
    let sink = Arc::new(Offline(Mutex::new(Vec::new())));
    let (_wake_tx, wake) = tokio::sync::watch::channel(0u64);
    let (_pace, pace) = tokio::sync::watch::channel(Default::default());
    let task = tokio::spawn(crate::realtime::watch(conn, store, sink.clone(), wake, pace));
    // Les stats arrivent une fois par minute ; la caméra doit tomber après la première (sinon : « déjà hors ligne »).
    for _ in 0..240 {
        if !sink.0.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
    task.abort();
    assert_eq!(*sink.0.lock().unwrap(), vec![camera], "seule la caméra figée est signalée");
}

/// Mot de passe refusé : signalé une seule fois, même si chaque changement de réseau relance un essai.
#[tokio::test]
async fn refused_login_is_reported_once() {
    use std::sync::Mutex;
    let local = MockServer::start().await;
    Mock::given(path("/api/version")).respond_with(ResponseTemplate::new(401)).mount(&local).await;
    Mock::given(path("/api/login")).respond_with(ResponseTemplate::new(401)).mount(&local).await;
    let conn = Arc::new(ServerConn::build(&settings(Some(local.uri()), None, AuthKind::Frigate), &secrets()).unwrap());
    let (store, _dir) = store().await;
    struct Auth(Mutex<Vec<bool>>);
    impl crate::realtime::Sink for Auth {
        fn notify(&self, _: notify::NotificationRequest) {}
        fn auth_required(&self, _: i64, sso: bool) {
            self.0.lock().unwrap().push(sso);
        }
    }
    let sink = Arc::new(Auth(Mutex::new(Vec::new())));
    let (wake_tx, wake) = tokio::sync::watch::channel(0u64);
    let (_pace, pace) = tokio::sync::watch::channel(Default::default());
    let task = tokio::spawn(crate::realtime::watch(conn, store, sink.clone(), wake, pace));
    let logins = async || {
        local.received_requests().await.unwrap().iter().filter(|r| r.url.path() == "/api/login").count()
    };
    for attempt in 1..=3 {
        for _ in 0..100 {
            if logins().await >= attempt {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        assert!(logins().await >= attempt, "essai {attempt}");
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        wake_tx.send_modify(|n| *n += 1);
    }
    task.abort();
    assert_eq!(*sink.0.lock().unwrap(), vec![false], "un seul signalement, sans parler de SSO");
}

/// Caméra qui se tait sans fermer : le flux MP4 se termine, sinon l'image resterait figée sans que l'app le sache.
#[tokio::test]
async fn silent_live_stream_ends() {
    use futures_util::{SinkExt, StreamExt};
    use tokio_tungstenite::tungstenite::Message as WsMsg;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        let (tcp, _) = listener.accept().await.unwrap();
        let mut ws = tokio_tungstenite::accept_async(tcp).await.unwrap();
        ws.next().await;
        ws.send(WsMsg::Text(r#"{"type":"mse","value":"video/mp4"}"#.into())).await.unwrap();
        ws.send(WsMsg::Binary(vec![1, 2, 3].into())).await.unwrap();
        while ws.next().await.is_some() {}
    });
    let conn =
        Arc::new(ServerConn::build(&settings(Some(format!("http://127.0.0.1:{port}")), None, AuthKind::None), &secrets()).unwrap());
    conn.set_route(Route::Local);
    let servers = Servers::default();
    servers.write().unwrap().insert(1, conn);
    let proxy = MediaProxy::start(servers).await.unwrap();
    let tls = crate::tls::client_config(None, None).unwrap();
    let http = reqwest::Client::builder().tls_backend_preconfigured(tls).no_proxy().build().unwrap();
    let read = async { http.get(proxy.url(1, "/live/cam.mp4")).send().await.unwrap().bytes().await.unwrap() };
    let body = tokio::time::timeout(std::time::Duration::from_secs(5), read).await.expect("flux jamais terminé");
    assert_eq!(&body[..], &[1, 2, 3]);
}

/// Contre un vrai Frigate : le direct MP4 dure, sans trou ni fin.
#[tokio::test]
#[ignore = "demande un vrai Frigate (FRIGATE_DEMO)"]
async fn real_frigate_live_stream_keeps_going() {
    use futures_util::StreamExt;
    let dir = std::env::var("FRIGATE_DEMO_DIR").unwrap();
    let mut s = settings(Some(std::env::var("FRIGATE_DEMO").unwrap()), None, AuthKind::Frigate);
    s.local_tls_pin = Some(std::env::var("FRIGATE_DEMO_PIN").unwrap());
    let password = std::fs::read_to_string(format!("{dir}/admin.pw")).unwrap().trim().to_owned();
    let conn = Arc::new(
        ServerConn::build(&s, &ServerSecrets { password: Some(password), ..Default::default() }).unwrap(),
    );
    conn.ensure_session().await.unwrap();
    let servers = Servers::default();
    servers.write().unwrap().insert(1, conn);
    let proxy = MediaProxy::start(servers).await.unwrap();
    let tls = crate::tls::client_config(None, None).unwrap();
    let http = reqwest::Client::builder().tls_backend_preconfigured(tls).no_proxy().build().unwrap();
    let mut body = http.get(proxy.url(1, "/live/entree.mp4")).send().await.unwrap().bytes_stream();
    let start = std::time::Instant::now();
    let (mut last, mut gap, mut bytes) = (start, 0.0f64, 0);
    while start.elapsed().as_secs() < 45 {
        let Ok(chunk) = tokio::time::timeout(std::time::Duration::from_secs(20), body.next()).await else { break };
        let Some(chunk) = chunk else { break };
        bytes += chunk.unwrap().len();
        gap = gap.max(last.elapsed().as_secs_f64());
        last = std::time::Instant::now();
    }
    println!("{:.1} s, {bytes} octets, plus long silence {gap:.1} s", start.elapsed().as_secs_f64());
    assert!(start.elapsed().as_secs() >= 45, "direct terminé tout seul");
}

/// Réveil par Google : la lecture chaque minute ne s'espace qu'après un vrai réveil, et revient si une alerte passe sans.
#[tokio::test]
async fn account_wins_over_the_web_page_session_and_sees_role_changes() {
    use wiremock::matchers::header;
    let frigate = MockServer::start().await;
    let ok = |v: serde_json::Value| ResponseTemplate::new(200).set_body_json(v);
    Mock::given(path("/api/version")).respond_with(ResponseTemplate::new(200).set_body_string("0.18.4")).mount(&frigate).await;
    Mock::given(path("/api/config")).respond_with(ok(serde_json::json!({ "auth": { "enabled": true } }))).mount(&frigate).await;
    let login = |jwt: &str| ResponseTemplate::new(200).insert_header("set-cookie", format!("frigate_token={jwt}; Path=/"));
    Mock::given(path("/api/login")).respond_with(login("ancien")).up_to_n_times(1).mount(&frigate).await;
    Mock::given(path("/api/login")).respond_with(login("nouveau")).mount(&frigate).await;
    for (jwt, role) in [("ancien", "viewer"), ("nouveau", "admin")] {
        Mock::given(path("/api/profile"))
            .and(header("cookie", format!("frigate_token={jwt}")))
            .respond_with(ok(serde_json::json!({ "username": "moi", "role": role })))
            .mount(&frigate)
            .await;
    }
    Mock::given(path("/api/profile")).respond_with(ResponseTemplate::new(401)).with_priority(9).mount(&frigate).await;

    let conn = ServerConn::build(&settings(Some(frigate.uri()), None, AuthKind::Frigate), &secrets()).unwrap();
    crate::push::check_admin(&conn).await.unwrap(); // rôle passé à admin : la nouvelle session le voit

    let page = "p_session=1; frigate_token=page-web";
    for (kind, kept) in [(AuthKind::Frigate, false), (AuthKind::None, true)] {
        let conn = ServerConn::build(&settings(None, Some("https://cam.example".into()), kind), &secrets()).unwrap();
        conn.set_sso_cookies(page);
        let sent = conn.cookies_for("https://cam.example/");
        assert!(sent.contains("p_session=1"));
        assert_eq!(sent.contains("page-web"), kept, "{sent}");
    }
}

#[tokio::test]
async fn push_test_failure_names_its_cause() {
    let frigate = MockServer::start().await;
    let get = |p: &str, v: serde_json::Value| Mock::given(path(p.to_owned())).respond_with(ResponseTemplate::new(200).set_body_json(v));
    Mock::given(path("/api/version")).respond_with(ResponseTemplate::new(200).set_body_string("0.18.4")).mount(&frigate).await;
    get("/api/config", serde_json::json!({ "auth": { "enabled": true } })).mount(&frigate).await;
    get("/api/stats", serde_json::json!({ "cameras": {}, "service": { "uptime": 100 } })).mount(&frigate).await;
    let user = |name: &str, role: &str| serde_json::json!({ "username": name, "role": role });
    get("/api/profile", user("sso", "viewer")).up_to_n_times(1).mount(&frigate).await;
    get("/api/profile", user("sso", "admin")).mount(&frigate).await;
    get("/api/users", serde_json::json!([user("admin", "admin")])).up_to_n_times(1).mount(&frigate).await;
    get("/api/users", serde_json::json!([user("admin", "admin"), user("sso", "admin")])).mount(&frigate).await;
    get("/api/logs/frigate", serde_json::json!({ "totalLines": 1, "lines": ["ok"] })).up_to_n_times(1).mount(&frigate).await;
    get("/api/logs/frigate", serde_json::json!({ "totalLines": 2, "lines": [
        "2026-12-23 frigate.comms.webpush ERROR : Error processing notification: HTTPSConnectionPool(host='fcm.googleapis.com'): url: /fcm/send/jeton-secret (Caused by x)", "autre"
    ] })).mount(&frigate).await;

    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[7u8; 32]).await.unwrap();
    let conn = Arc::new(ServerConn::build(&settings(Some(frigate.uri()), None, AuthKind::None), &secrets()).unwrap());
    core.servers.write().unwrap().insert(1, conn);
    let refused = core.push_test(1).await.unwrap_err().to_string();
    assert!(refused.contains("administrateur"), "{refused}");

    let now = crate::realtime::now_ts();
    // Ordre des causes : compte inconnu, pas de redémarrage, rien au journal, échec au journal.
    for (since, cause) in [(0.0, "« sso »"), (now - 50.0, "redémarré"), (now - 500.0, "aucun échec"), (now - 500.0, "Frigate : Error processing")] {
        let endpoint = Some("https://fcm.googleapis.com/fcm/send/jeton-secret".to_owned());
        core.store.set_push(1, &crate::push::PushState { endpoint, since, ok: true, ..Default::default() }).await.unwrap();
        core.push_diagnose(1).await.unwrap();
        let st = core.store.push(1).await.unwrap();
        let error = st.error.unwrap();
        assert!(error.contains(cause), "{error}");
        assert!(!error.contains("jeton-secret"));
        assert!(!st.ok);
        assert_eq!(st.endpoint.is_none(), cause == "« sso »");
    }
}

#[tokio::test]
async fn push_is_trusted_only_after_a_real_wakeup() {
    struct Quiet;
    impl crate::realtime::Sink for Quiet {
        fn notify(&self, _: notify::NotificationRequest) {}
        fn auth_required(&self, _: i64, _: bool) {}
    }
    use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
    let frigate = MockServer::start().await;
    version_ok(&frigate).await;
    let config = |on: bool, email: &str| ResponseTemplate::new(200).set_body_json(serde_json::json!({
        "cameras": { "rue": { "notifications": { "enabled": on } } }, "notifications": { "enabled": on, "email": email }
    }));
    Mock::given(path("/api/config")).respond_with(config(false, "")).up_to_n_times(1).mount(&frigate).await;
    Mock::given(path("/api/config")).respond_with(config(true, "")).up_to_n_times(1).mount(&frigate).await;
    Mock::given(path("/api/config")).respond_with(config(true, "a@example.com")).mount(&frigate).await;
    let mut point = [7u8; 65];
    point[0] = 4;
    let key = B64.encode(point);
    Mock::given(path("/api/notifications/pubkey")).respond_with(ResponseTemplate::new(200).set_body_json(&key)).mount(&frigate).await;
    Mock::given(path("/api/notifications/register")).respond_with(ResponseTemplate::new(200)).mount(&frigate).await;

    let dir = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&dir.path().join("c.db"), &[7u8; 32]).await.unwrap();
    assert!(!core.push_ready().await, "aucun serveur");
    let conn = Arc::new(ServerConn::build(&settings(Some(frigate.uri()), None, AuthKind::None), &secrets()).unwrap());
    core.servers.write().unwrap().insert(1, conn.clone());

    for missing in ["désactivées", "e-mail"] {
        assert!(core.push_keys().await.unwrap().is_empty());
        assert!(core.store.push(1).await.unwrap().error.unwrap().contains(missing));
    }
    let token = "abcdefghijk:APA91b_test-jeton";
    assert!(core.push_registered(1, token).await.is_err(), "rien n'a été demandé");
    assert_eq!(core.push_keys().await.unwrap(), [(1, key.clone())]);
    assert!(core.push_registered(1, "../../autre?x=1&y=jeton").await.is_err());
    core.push_failed(1, "SERVICE_NOT_AVAILABLE").await.unwrap();
    assert!(core.push_states().await.unwrap()[0].1.error.as_deref().unwrap().contains("SERVICE_NOT_AVAILABLE"));
    core.push_registered(1, token).await.unwrap();
    core.push_registered(1, token).await.unwrap();
    assert_eq!(core.push_states().await.unwrap()[0].1.error, None, "une inscription réussie efface l'erreur");
    let sent: Vec<_> = frigate.received_requests().await.unwrap().into_iter().filter(|r| r.url.path().ends_with("/register")).collect();
    assert_eq!(sent.len(), 1, "une seule inscription");
    let sub: serde_json::Value = serde_json::from_slice(&sent[0].body).unwrap();
    assert_eq!(sub["sub"]["endpoint"], format!("https://fcm.googleapis.com/fcm/send/{token}"));
    assert_eq!(B64.decode(sub["sub"]["keys"]["p256dh"].as_str().unwrap()).unwrap().len(), 65);
    assert_eq!(B64.decode(sub["sub"]["keys"]["auth"].as_str().unwrap()).unwrap().len(), 16);

    assert!(!core.push_ready().await, "inscrit, mais rien de reçu");
    core.push_received(1, "autre-cle").await.unwrap();
    assert!(!core.push_ready().await, "réveil d'un autre Frigate");
    core.push_received(1, &key[..16]).await.unwrap();
    assert!(core.push_ready().await);

    // Lecture programmée : une alerte annoncée par un réveil, puis une autre passée sans.
    let now = crate::realtime::now_ts();
    let alert = |t: f64| ResponseTemplate::new(200).set_body_json([serde_json::json!({
        "id": format!("{t}"), "camera": "rue", "start_time": t, "end_time": null, "severity": "alert", "thumb_path": "",
        "data": { "objects": ["person"] }
    })]);
    Mock::given(path("/api/review")).respond_with(alert(now - 300.0)).mount(&frigate).await;
    for (last, trusted) in [(now - 299.0, true), (now - 900.0, false)] {
        let mut st = core.store.push(1).await.unwrap();
        (st.ok, st.last) = (true, last);
        core.store.set_push(1, &st).await.unwrap();
        core.store.set_poll_cursor(1, now - 600.0).await.unwrap();
        crate::realtime::poll_once(&conn, &core.store, &Quiet, &mut Default::default()).await.unwrap();
        assert_eq!(core.push_ready().await, trusted);
    }

    assert_eq!(core.push_forget().await.unwrap(), [(1, key)]);
    assert_eq!(core.store.push(1).await.unwrap(), Default::default());
}

/// Vrai Frigate (`tools/frigate-demo`, notifications activées) : inscription d'un faux jeton, redémarrage, essai. L'envoi
/// vers `fcm.googleapis.com` se lit dans les journaux de Frigate (`frigate.comms.webpush`).
#[tokio::test]
#[ignore = "demande le Frigate de démo, qui redémarre"]
async fn real_frigate_registers_a_phone_and_sends() {
    let dir = std::env::var("FRIGATE_DEMO_DIR").unwrap();
    let mut s = settings(Some(std::env::var("FRIGATE_DEMO").unwrap()), None, AuthKind::Frigate);
    s.local_tls_pin = Some(std::env::var("FRIGATE_DEMO_PIN").unwrap());
    let password = Some(std::fs::read_to_string(format!("{dir}/admin.pw")).unwrap().trim().to_owned());
    let tmp = tempfile::tempdir().unwrap();
    let core = crate::Core::open(&tmp.path().join("c.db"), &[7u8; 32]).await.unwrap();
    let id = core.save_server(&ServerSettings { id: 0, ..s }, Some(ServerSecrets { password, ..Default::default() })).await.unwrap();
    let keys = core.push_keys().await.unwrap();
    assert_eq!(keys.len(), 1, "{:?}", core.push_states().await.unwrap());
    core.push_registered(id, "essai-vigynox:APA91b_faux-jeton").await.unwrap();
    core.restart_frigate(id).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_secs(15)).await;
    for _ in 0..60 {
        if core.stats(id).await.is_ok() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
    }
    // Sans politique de redémarrage, le conteneur de démo s'arrête : `docker update --restart always frigate-demo` avant.
    core.push_test(id).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_secs(14)).await;
    core.push_diagnose(id).await.unwrap();
    println!("{:?}", core.push_states().await.unwrap());
}
