use super::*;

fn client(server_id: &str, user_id: &str) -> (JellyfinClient, PathBuf) {
    // One unique folder per call: the tests run in parallel and one of them deletes its folder at the end.
    let dir = std::env::temp_dir().join(format!(
        "playfin-test-{}-{server_id}-{user_id}-{}",
        std::process::id(),
        uuid::Uuid::new_v4()
    ));
    let info = SessionInfo {
        server_url: "http://localhost:8096".into(),
        server_id: server_id.into(),
        user_id: user_id.into(),
        access_token: "token".into(),
    };
    (JellyfinClient::restore(info, dir.to_str().unwrap()), dir)
}

fn movie() -> Movie {
    serde_json::from_str(
        r#"{"Id":"abc","Name":"Zoë","ProductionYear":2001,"Genres":["Comedy"],
            "UserData":{"PlaybackPositionTicks":6000000000,"Played":false,"PlayedPercentage":12.5}}"#,
    )
    .unwrap()
}

#[test]
fn parent_id_parses_and_survives_the_disk_cache() {
    let song: Movie =
        serde_json::from_str(r#"{"Id":"s1","Name":"Song","ParentId":"album-1"}"#).unwrap();
    assert_eq!(song.parent_id.as_deref(), Some("album-1"));
    let back: Movie = serde_json::from_str(&serde_json::to_string(&song).unwrap()).unwrap();
    assert_eq!(back.parent_id.as_deref(), Some("album-1"));
    // Items cached before the field existed still load.
    let old: Movie = serde_json::from_str(r#"{"Id":"s2","Name":"Old"}"#).unwrap();
    assert_eq!(old.parent_id, None);
}

#[test]
fn image_tags_parse_from_jellyfin_and_survive_the_disk_cache() {
    let m: Movie = serde_json::from_str(
        r#"{"Id":"e1","Name":"Ep","ImageTags":{"Primary":"aaa","Logo":"bbb"},
            "BackdropImageTags":["ccc"],"SeriesPrimaryImageTag":"ddd","ParentBackdropImageTags":["eee"]}"#,
    )
    .unwrap();
    assert_eq!(m.image_tags.len(), 2);
    assert_eq!(m.backdrop_image_tags, vec!["ccc"]);
    assert_eq!(m.series_primary_image_tag.as_deref(), Some("ddd"));
    assert_eq!(m.parent_backdrop_image_tags, vec!["eee"]);

    let back: Movie = serde_json::from_str(&serde_json::to_string(&m).unwrap()).unwrap();
    assert_eq!(back.image_tags.len(), 2);
    assert!(
        back.image_tags
            .iter()
            .any(|t| t.kind == "Logo" && t.tag == "bbb")
    );

    // Old cache or item without an image: no required field.
    assert!(movie().image_tags.is_empty());
}

#[test]
fn backdrop_blur_hash_is_copied_from_image_blur_hashes() {
    let mut value: serde_json::Value = serde_json::from_str(
        r#"{"Items":[{"Id":"a","Name":"A","ImageBlurHashes":{"Primary":{"t1":"PRIM"},"Backdrop":{"t2":"BACK"}}},
                     {"Id":"b","Name":"B"}],"TotalRecordCount":2}"#,
    )
    .unwrap();
    copy_backdrop_blur_hashes(&mut value);
    let a: Movie = serde_json::from_value(value["Items"][0].clone()).unwrap();
    let b: Movie = serde_json::from_value(value["Items"][1].clone()).unwrap();
    assert_eq!(a.backdrop_blur_hash.as_deref(), Some("BACK"));
    assert_eq!(a.primary_blur_hash.as_deref(), Some("PRIM"));
    assert_eq!(b.backdrop_blur_hash, None);
}

#[test]
fn image_url_includes_a_sanitized_tag() {
    let (client, dir) = client("srv1", "user1");
    let plain = client.image_url("abc", ImageKind::Primary, 450, None);
    assert!(!plain.contains("tag="));
    let tagged = client.image_url("abc", ImageKind::Primary, 450, Some("a1b2&x=y".into()));
    assert!(tagged.ends_with("&tag=a1b2xy"));
    assert!(
        !client
            .image_url("abc", ImageKind::Logo, 100, Some(String::new()))
            .contains("tag=")
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn cache_round_trip() {
    let (client, dir) = client("srv1", "user1");
    assert!(client.cache_read::<Vec<Movie>>("movies").is_none());

    client.cache_write("movies", &vec![movie()]);
    let back: Vec<Movie> = client.cache_read("movies").unwrap();
    assert_eq!(back.len(), 1);
    assert_eq!(back[0].name, "Zoë");
    assert_eq!(
        back[0].user_data.as_ref().unwrap().playback_position_ticks,
        6_000_000_000
    );

    client.clear_cache();
    assert!(client.cache_read::<Vec<Movie>>("movies").is_none());
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn cache_isolation_by_server_and_user() {
    let base_dir = std::env::temp_dir().join(format!("playfin-isolation-{}", std::process::id()));
    let base_str = base_dir.to_str().unwrap();

    // Server A, User 1
    let client_a1 = JellyfinClient::restore(
        SessionInfo {
            server_url: "http://srv-a:8096".into(),
            server_id: "server-a".into(),
            user_id: "user-1".into(),
            access_token: "tok-a1".into(),
        },
        base_str,
    );

    // Server B, User 1 (same user ID on different server)
    let client_b1 = JellyfinClient::restore(
        SessionInfo {
            server_url: "http://srv-b:8096".into(),
            server_id: "server-b".into(),
            user_id: "user-1".into(),
            access_token: "tok-b1".into(),
        },
        base_str,
    );

    // Server A, User 2 (different user on same server)
    let client_a2 = JellyfinClient::restore(
        SessionInfo {
            server_url: "http://srv-a:8096".into(),
            server_id: "server-a".into(),
            user_id: "user-2".into(),
            access_token: "tok-a2".into(),
        },
        base_str,
    );

    // Write movie to Server A, User 1
    client_a1.cache_write("movies", &vec![movie()]);

    // Verify Server A User 1 can read it
    assert_eq!(
        client_a1.cache_read::<Vec<Movie>>("movies").unwrap().len(),
        1
    );

    // Verify Server B User 1 cannot see it (isolated by server_id)
    assert!(client_b1.cache_read::<Vec<Movie>>("movies").is_none());

    // Verify Server A User 2 cannot see it (isolated by user_id)
    assert!(client_a2.cache_read::<Vec<Movie>>("movies").is_none());

    // Clearing Server A User 1 cache does not affect other paths
    client_a1.clear_cache();
    assert!(client_a1.cache_read::<Vec<Movie>>("movies").is_none());

    let _ = std::fs::remove_dir_all(base_dir);
}

#[test]
fn corrupt_cache_is_ignored() {
    let (client, dir) = client("srv2", "user2");
    client.cache_write("home", &Home::default());
    std::fs::write(dir.join("srv2").join("user2").join("home.json"), "not json").unwrap();
    assert!(client.cache_read::<Home>("home").is_none());
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn path_traversal_is_prevented() {
    let (client, dir) = client("../../evil_srv", "../../evil_user");
    let expected = dir.join("evil_srv").join("evil_user");
    assert_eq!(client.profile_cache_dir().unwrap(), expected);
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn items_or_list_deserializes_both_formats() {
    let object_json = r#"{"Items":[{"Id":"m1","Name":"Film 1"}]}"#;
    let list_json = r#"[{"Id":"m2","Name":"Film 2"}]"#;

    let obj: ItemsOrList = serde_json::from_str(object_json).unwrap();
    let list: ItemsOrList = serde_json::from_str(list_json).unwrap();

    let v1 = obj.into_vec();
    assert_eq!(v1.len(), 1);
    assert_eq!(v1[0].name, "Film 1");

    let v2 = list.into_vec();
    assert_eq!(v2.len(), 1);
    assert_eq!(v2[0].name, "Film 2");
}

#[tokio::test]
async fn test_home_unreachable_server_preserves_cache() {
    let dir = std::env::temp_dir().join(format!("playfin-home-unreachable-{}", std::process::id()));
    let dir_str = dir.to_str().unwrap();

    // Client configured towards an unreachable port
    let client = JellyfinClient::restore(
        SessionInfo {
            server_url: "http://127.0.0.1:54321".into(),
            server_id: "test-srv".into(),
            user_id: "test-usr".into(),
            access_token: "test-token".into(),
        },
        dir_str,
    );

    // Valid home data pre-saved in the cache
    let initial_home = Home {
        resume: vec![movie()],
        next_up: vec![],
        latest: vec![movie()],
    };
    client.cache_write("home", &initial_home);

    let cached_before = client.cached_home().await;
    assert_eq!(cached_before.resume.len(), 1);

    // home() must fail with ServerUnreachable or Network, and NOT return Ok(empty)
    let result = client.home().await;
    assert!(
        result.is_err(),
        "home() must fail when the server is unreachable"
    );
    match result.unwrap_err() {
        JellyfinError::ServerUnreachable(_) | JellyfinError::Network(_) => {}
        other => panic!("Expected ServerUnreachable or Network, got {:?}", other),
    }

    // The cache on disk MUST NOT have been overwritten
    let cached_after = client.cached_home().await;
    assert_eq!(
        cached_after.resume.len(),
        1,
        "The valid cache must not be overwritten on a network failure"
    );
    assert_eq!(cached_after.resume[0].name, "Zoë");

    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn test_quick_connect_state_deserialization() {
    let json_init = r#"{"Code":"849201","Secret":"sec-abc-123","Authenticated":false}"#;
    let state_init: QuickConnectState = serde_json::from_str(json_init).unwrap();
    assert_eq!(state_init.code, "849201");
    assert_eq!(state_init.secret, "sec-abc-123");
    assert!(!state_init.authenticated);

    let json_auth = r#"{"Code":"849201","Secret":"sec-abc-123","Authenticated":true}"#;
    let state_auth: QuickConnectState = serde_json::from_str(json_auth).unwrap();
    assert!(state_auth.authenticated);
}

#[test]
fn test_core_version() {
    assert_eq!(core_version(), env!("CARGO_PKG_VERSION"));
}

#[test]
fn test_decode_blurhash_export() {
    let hash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj";
    let rgba = decode_blurhash(hash, 20, 20).expect("Should decode successfully");
    assert_eq!(rgba.len(), 20 * 20 * 4);
    for (i, &b) in rgba.iter().enumerate() {
        if i % 4 == 3 {
            assert_eq!(b, 255);
        }
    }

    let invalid = decode_blurhash("invalid", 20, 20);
    assert!(matches!(invalid, Err(JellyfinError::Decode(_))));
}

#[test]
fn test_movie_deserialization_with_image_blur_hashes_tagged() {
    let json = r#"{
        "Id": "mov-1",
        "Name": "Inception",
        "PrimaryImageAspectRatio": 1.7777777777777777,
        "ImageBlurHashes": {
            "Primary": {
                "tag1": "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
            },
            "Backdrop": {
                "tag2": "LGF5?xYk^6#M@-5c2xXT8^ofIzqe"
            }
        }
    }"#;

    let movie: Movie = serde_json::from_str(json).unwrap();
    assert_eq!(movie.id, "mov-1");
    assert_eq!(movie.name, "Inception");
    assert_eq!(
        movie.primary_blur_hash.as_deref(),
        Some("LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    );
    assert_eq!(movie.primary_image_aspect_ratio, Some(1.7777777777777777));
}

#[test]
fn test_movie_deserialization_with_image_blur_hashes_untagged_string() {
    let json = r#"{
        "Id": "mov-2",
        "Name": "The Matrix",
        "PrimaryImageAspectRatio": 1.5,
        "ImageBlurHashes": {
            "Primary": "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
        }
    }"#;

    let movie: Movie = serde_json::from_str(json).unwrap();
    assert_eq!(movie.id, "mov-2");
    assert_eq!(
        movie.primary_blur_hash.as_deref(),
        Some("LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    );
    assert_eq!(movie.primary_image_aspect_ratio, Some(1.5));
}

#[test]
fn test_movie_deserialization_from_cache_and_roundtrip() {
    let json = r#"{
        "Id": "mov-3",
        "Name": "Interstellar",
        "PrimaryBlurHash": "LEHV6nWB2yk8pyo0adR*.7kCMdnj",
        "PrimaryImageAspectRatio": 1.78
    }"#;

    let movie: Movie = serde_json::from_str(json).unwrap();
    assert_eq!(
        movie.primary_blur_hash.as_deref(),
        Some("LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    );
    assert_eq!(movie.primary_image_aspect_ratio, Some(1.78));

    let serialized = serde_json::to_string(&movie).unwrap();
    let back: Movie = serde_json::from_str(&serialized).unwrap();
    assert_eq!(back.primary_blur_hash, movie.primary_blur_hash);
    assert_eq!(
        back.primary_image_aspect_ratio,
        movie.primary_image_aspect_ratio
    );
}

#[test]
fn test_movie_deserialization_without_primary_blur_hash() {
    let json1 = r#"{"Id":"m1","Name":"Film 1"}"#;
    let m1: Movie = serde_json::from_str(json1).unwrap();
    assert_eq!(m1.primary_blur_hash, None);
    assert_eq!(m1.primary_image_aspect_ratio, None);

    let json2 = r#"{
        "Id": "m2",
        "Name": "Film 2",
        "ImageBlurHashes": {
            "Backdrop": { "tag": "LGF5?xYk^6#M@-5c2xXT8^ofIzqe" }
        }
    }"#;
    let m2: Movie = serde_json::from_str(json2).unwrap();
    assert_eq!(m2.primary_blur_hash, None);

    let json3 = r#"{
        "Id": "m3",
        "Name": "Film 3",
        "ImageBlurHashes": {
            "Primary": {}
        }
    }"#;
    let m3: Movie = serde_json::from_str(json3).unwrap();
    assert_eq!(m3.primary_blur_hash, None);
}

#[tokio::test]
async fn test_on_network_changed_empty_addresses() {
    let temp = std::env::temp_dir().join(format!("test_client_{}", std::process::id()));
    let client = JellyfinClient::new("http://localhost:8096", temp.to_str().unwrap());
    let res = client.on_network_changed(vec![], "server-123").await;
    match res {
        Err(JellyfinError::InvalidInput(_)) => {}
        other => panic!("Expected InvalidInput on empty addresses, got {:?}", other),
    }
    let _ = std::fs::remove_dir_all(temp);
}

#[tokio::test]
async fn test_on_network_changed_unreachable_server_returns_err() {
    let temp = std::env::temp_dir().join(format!("test_client_err_{}", std::process::id()));
    let client = JellyfinClient::new("http://localhost:8096", temp.to_str().unwrap());
    let addrs = vec![ServerAddress::new("http://127.0.0.1:1", "Dead", 1)];
    let res = client.on_network_changed(addrs, "server-123").await;
    match res {
        Err(JellyfinError::ServerUnreachable(_)) => {}
        other => panic!("Expected ServerUnreachable on dead host, got {:?}", other),
    }
    let _ = std::fs::remove_dir_all(temp);
}

#[tokio::test]
async fn test_on_network_changed_success_and_mismatch() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let port = addr.port();

    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            tokio::spawn(async move {
                let mut buf = [0u8; 1024];
                let _ = socket.read(&mut buf).await;
                let body = r#"{"Id":"srv-target-1","ServerName":"Mock Server","Version":"10.9.7"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let temp = std::env::temp_dir().join(format!("test_client_mock_{}", std::process::id()));
    let client = JellyfinClient::new("http://localhost:8096", temp.to_str().unwrap());
    let mock_url = format!("http://127.0.0.1:{port}");
    let addrs = vec![ServerAddress::new(&mock_url, "Mock", 1)];

    // Success when expected_server_id matches
    let res = client
        .on_network_changed(addrs.clone(), "srv-target-1")
        .await
        .unwrap();
    assert!(res.is_some());
    assert_eq!(res.unwrap().url, mock_url);

    // Mismatch when expected_server_id does not match returns ServerMismatch
    let err = client.on_network_changed(addrs, "different-id").await;
    match err {
        Err(JellyfinError::ServerMismatch(msg)) => {
            assert!(msg.contains("different-id"));
        }
        other => panic!("Expected ServerMismatch on ID mismatch, got {:?}", other),
    }

    let _ = std::fs::remove_dir_all(temp);
}

/// Fake server: authentication succeeds without `ServerId`; `/System/Info/Public` answers
/// with `public_status` (200 = identifier `srv-probed`).
async fn spawn_auth_server(public_status: u16) -> u16 {
    spawn_auth_server_logging(public_status, std::sync::Arc::new(Mutex::new(Vec::new()))).await
}

async fn spawn_auth_server_logging(
    public_status: u16,
    log: std::sync::Arc<Mutex<Vec<String>>>,
) -> u16 {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            let log = log.clone();
            tokio::spawn(async move {
                let mut buf = [0u8; 2048];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let request = String::from_utf8_lossy(&buf[..n]).to_string();
                log.lock()
                    .unwrap()
                    .push(request.lines().next().unwrap_or("").to_string());
                let (status, body) = if request.contains("/Users/AuthenticateByName") {
                    (
                        200,
                        r#"{"AccessToken":"tok","User":{"Id":"user-1","Name":"Ana"}}"#,
                    )
                } else if public_status == 200 {
                    (
                        200,
                        r#"{"Id":"srv-probed","ServerName":"Mock","Version":"10.9.7"}"#,
                    )
                } else {
                    (public_status, "{}")
                };
                let resp = format!(
                    "HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });
    port
}

#[tokio::test]
async fn test_login_without_server_id_uses_probed_id() {
    let port = spawn_auth_server(200).await;
    let temp = std::env::temp_dir().join(format!("test_login_probe_{}", std::process::id()));
    let client = JellyfinClient::new(&format!("http://127.0.0.1:{port}"), temp.to_str().unwrap());
    client.login("ana", "pw").await.unwrap();
    assert_eq!(client.server_id().as_deref(), Some("srv-probed"));
    let _ = std::fs::remove_dir_all(temp);
}

#[tokio::test]
async fn test_login_without_server_id_fails_when_probe_fails() {
    let log = std::sync::Arc::new(Mutex::new(Vec::new()));
    let port = spawn_auth_server_logging(500, log.clone()).await;
    let temp = std::env::temp_dir().join(format!("test_login_noprobe_{}", std::process::id()));
    let client = JellyfinClient::new(&format!("http://127.0.0.1:{port}"), temp.to_str().unwrap());
    // No "default" session: sign-in fails rather than bypassing the check.
    assert!(client.login("ana", "pw").await.is_err());
    assert_eq!(client.server_id(), None);
    // The token created by the server is revoked as best we can.
    assert!(
        log.lock()
            .unwrap()
            .iter()
            .any(|l| l.starts_with("POST /Sessions/Logout"))
    );
    let _ = std::fs::remove_dir_all(temp);
}

fn fresh_dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("{name}_{}", uuid::Uuid::new_v4()));
    let _ = std::fs::remove_dir_all(&dir);
    dir
}

fn sample_session() -> SessionInfo {
    SessionInfo {
        server_url: "http://127.0.0.1:1".into(),
        server_id: "srv".into(),
        user_id: "user".into(),
        access_token: "tok".into(),
    }
}

#[test]
fn test_new_installation_gets_unique_persisted_device_id() {
    let dir_a = fresh_dir("dev_a");
    let dir_b = fresh_dir("dev_b");
    let a1 = JellyfinClient::new("http://127.0.0.1:1", dir_a.to_str().unwrap());
    let a2 = JellyfinClient::new("http://127.0.0.1:1", dir_a.to_str().unwrap());
    let b = JellyfinClient::new("http://127.0.0.1:1", dir_b.to_str().unwrap());

    assert_ne!(a1.device_id, LEGACY_DEVICE_ID);
    assert_eq!(
        a1.device_id, a2.device_id,
        "the identifier must survive a restart"
    );
    assert_ne!(
        a1.device_id, b.device_id,
        "two installations do not share an identifier"
    );
    assert!(
        a1.auth_header()
            .contains(&format!(r#"DeviceId="{}""#, a1.device_id))
    );
    let _ = std::fs::remove_dir_all(dir_a);
    let _ = std::fs::remove_dir_all(dir_b);
}

#[test]
fn test_legacy_session_keeps_legacy_device_id_until_relogin() {
    let dir = fresh_dir("dev_legacy");
    // No recent installation: an already saved session keeps the old identifier.
    let restored = JellyfinClient::restore(sample_session(), dir.to_str().unwrap());
    assert_eq!(restored.device_id, LEGACY_DEVICE_ID);
    assert!(
        !dir.join(DEVICE_ID_FILE).exists(),
        "restore does not create a new identifier"
    );

    // After a new sign-in (client created by `new`), the own identifier is used.
    let fresh = JellyfinClient::new("http://127.0.0.1:1", dir.to_str().unwrap());
    let restored_again = JellyfinClient::restore(sample_session(), dir.to_str().unwrap());
    assert_eq!(restored_again.device_id, fresh.device_id);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn test_library_cache_is_a_separate_sqlite_file_per_profile() {
    let dir = fresh_dir("lib_sqlite");
    let a = JellyfinClient::restore(sample_session(), dir.to_str().unwrap());
    let mut other = sample_session();
    other.user_id = "other-user".into();
    let b = JellyfinClient::restore(other, dir.to_str().unwrap());

    a.store_library_items("lib".into(), vec![movie()]).await;
    assert_eq!(a.cached_library_items("lib".into()).await.len(), 1);
    assert!(b.cached_library_items("lib".into()).await.is_empty());
    let db_a = a.user_cache_dir().unwrap().join("profile.sqlite");
    let db_b = b.user_cache_dir().unwrap().join("profile.sqlite");
    assert!(db_a.exists());
    assert_ne!(db_a, db_b);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn test_library_cache_keeps_the_whole_list() {
    let dir = fresh_dir("lib_cache");
    let client = JellyfinClient::restore(sample_session(), dir.to_str().unwrap());
    let items: Vec<Movie> = (0..250)
        .map(|i| serde_json::from_str(&format!(r#"{{"Id":"id-{i}","Name":"Film {i}"}}"#)).unwrap())
        .collect();

    assert!(client.cached_library_items("lib".into()).await.is_empty());
    client.store_library_items("lib".into(), items).await;

    let cached = client.cached_library_items("lib".into()).await;
    assert_eq!(
        cached.len(),
        250,
        "the whole library, not just the first page"
    );
    assert_eq!(cached[249].id, "id-249");
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn test_audio_and_video_stream_urls() {
    let dir = fresh_dir("stream_urls");
    let client = JellyfinClient::new("http://127.0.0.1:8096/", dir.to_str().unwrap());
    assert_eq!(
        client.stream_url("abc", None),
        "http://127.0.0.1:8096/Videos/abc/stream?static=true"
    );
    assert_eq!(
        client.audio_stream_url("abc"),
        "http://127.0.0.1:8096/Audio/abc/stream?static=true"
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn test_discovery_timeout_has_a_minimum() {
    assert_eq!(effective_discovery_timeout(0), Duration::from_millis(250));
    assert_eq!(
        effective_discovery_timeout(1500),
        Duration::from_millis(1500)
    );
}

#[test]
fn test_user_views_deserialization() {
    let json = r#"{
        "Items": [
            {
                "Id": "lib-1",
                "Name": "Films",
                "CollectionType": "movies",
                "ImageBlurHashes": {
                    "Primary": { "tag1": "LEHV6nWB2yk8pyo0adR*.7kCMdnj" }
                }
            },
            {
                "Id": "lib-2",
                "Name": "TV Shows",
                "CollectionType": "tvshows"
            }
        ],
        "TotalRecordCount": 2
    }"#;

    let response: ItemsResponse<UserView> = serde_json::from_str(json).unwrap();
    assert_eq!(response.total_record_count, Some(2));
    assert_eq!(response.items.len(), 2);
    assert_eq!(response.items[0].id, "lib-1");
    assert_eq!(response.items[0].name, "Films");
    assert_eq!(response.items[0].collection_type.as_deref(), Some("movies"));
    assert_eq!(
        response.items[0].primary_blur_hash.as_deref(),
        Some("LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    );
    assert_eq!(response.items[1].id, "lib-2");
    assert_eq!(response.items[1].name, "TV Shows");
    assert_eq!(
        response.items[1].collection_type.as_deref(),
        Some("tvshows")
    );
    assert_eq!(response.items[1].primary_blur_hash, None);
}

#[test]
fn test_library_page_deserialization() {
    let json = r#"{
        "Items": [
            {
                "Id": "mov-1",
                "Name": "Inception",
                "Type": "Movie",
                "ProductionYear": 2010
            }
        ],
        "TotalRecordCount": 1482
    }"#;

    let response: ItemsResponse<Movie> = serde_json::from_str(json).unwrap();
    assert_eq!(response.total_record_count, Some(1482));
    assert_eq!(response.items.len(), 1);
    assert_eq!(response.items[0].name, "Inception");

    let page = LibraryPage {
        items: response.items,
        total_record_count: response.total_record_count.unwrap(),
        start_index: 0,
    };
    assert_eq!(page.total_record_count, 1482);
    assert_eq!(page.start_index, 0);
    assert_eq!(page.items.len(), 1);
}

#[test]
fn favorite_flag_parses_and_defaults_to_false() {
    let fav: Movie = serde_json::from_str(
        r#"{"Id":"f1","Name":"Fav","UserData":{"Played":false,"IsFavorite":true}}"#,
    )
    .unwrap();
    assert!(fav.user_data.unwrap().is_favorite);
    // Old cache, written before the favourites: no required field.
    assert!(!movie().user_data.unwrap().is_favorite);
}

/// A signed-in client talking to a fake server.
fn client_of(server: &wiremock::MockServer) -> (JellyfinClient, PathBuf) {
    let (client, dir) = client("srv-http", "user-http");
    client.set_server_url(&server.uri());
    (client, dir)
}

#[tokio::test]
async fn artist_albums_asks_for_the_right_albums_and_reads_their_cover() {
    use wiremock::matchers::{method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/Items"))
        .and(query_param("albumArtistIds", "artist-1"))
        .and(query_param("includeItemTypes", "MusicAlbum"))
        .respond_with(ResponseTemplate::new(200).set_body_string(
            r#"{"Items":[{"Id":"empty","Name":"No cover","ImageTags":{}},
                {"Id":"ok","Name":"Album","ImageTags":{"Primary":"tag1"},"ImageBlurHashes":{"Primary":{"tag1":"HASH"}}}]}"#,
        ))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/Items"))
        .and(query_param("artistIds", "artist-1"))
        .respond_with(ResponseTemplate::new(200).set_body_string(r#"{"Items":[]}"#))
        .expect(1)
        .mount(&server)
        .await;

    let (client, dir) = client_of(&server);
    let albums = client
        .artist_albums("artist-1".into(), false)
        .await
        .unwrap();
    assert_eq!(albums.len(), 2);
    assert!(albums[0].image_tags.is_empty());
    assert_eq!(albums[1].image_tags[0].tag, "tag1");
    assert_eq!(albums[1].primary_blur_hash.as_deref(), Some("HASH"));
    assert!(
        client
            .artist_albums("artist-1".into(), true)
            .await
            .unwrap()
            .is_empty()
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn chapters_are_read_and_may_be_missing() {
    use wiremock::matchers::{method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};
    let server = MockServer::start().await;
    for (id, body) in [
        (
            "book",
            r#"{"Items":[{"Id":"book","Chapters":[{"StartPositionTicks":0,"Name":"Prologue"},{"StartPositionTicks":6000000000}]}]}"#,
        ),
        ("none", r#"{"Items":[{"Id":"none"}]}"#),
        ("null", r#"{"Items":[{"Id":"null","Chapters":null}]}"#),
        ("gone", r#"{"Items":[]}"#),
    ] {
        Mock::given(method("GET"))
            .and(path("/Items"))
            .and(query_param("ids", id))
            .and(query_param("fields", "Chapters"))
            .respond_with(ResponseTemplate::new(200).set_body_string(body))
            .mount(&server)
            .await;
    }
    let (client, dir) = client_of(&server);
    let chapters = client.chapters("book".into()).await.unwrap();
    assert_eq!(chapters.len(), 2);
    assert_eq!(chapters[0].name.as_deref(), Some("Prologue"));
    assert_eq!(chapters[1].name, None);
    assert_eq!(chapters[1].start_position_ticks, 6_000_000_000);
    for id in ["none", "null", "gone"] {
        assert!(client.chapters(id.into()).await.unwrap().is_empty(), "{id}");
    }
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn trickplay_describes_the_sheets_and_downloads_them_signed_in() {
    use wiremock::matchers::{header_regex, method, path, query_param};
    use wiremock::{Mock, MockServer, ResponseTemplate};
    let server = MockServer::start().await;
    for (id, body) in [
        (
            "film",
            r#"{"Items":[{"Id":"film","MediaSources":[{"Id":"film"}],"Trickplay":{"film":{"320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":720,"Interval":10000,"Bandwidth":5}}}}]}"#,
        ),
        ("none", r#"{"Items":[{"Id":"none"}]}"#),
        ("null", r#"{"Items":[{"Id":"null","Trickplay":null}]}"#),
    ] {
        Mock::given(method("GET"))
            .and(path("/Items"))
            .and(query_param("ids", id))
            .and(query_param("fields", "Trickplay,MediaSources"))
            .respond_with(ResponseTemplate::new(200).set_body_string(body))
            .mount(&server)
            .await;
    }
    Mock::given(method("GET"))
        .and(path("/Videos/film/Trickplay/320/3.jpg"))
        .and(query_param("mediaSourceId", "film"))
        .and(header_regex("Authorization", r#"Token="token""#))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(vec![1u8, 2, 3]))
        .expect(1)
        .mount(&server)
        .await;

    let (client, dir) = client_of(&server);
    let info = client.trickplay("film".into(), None).await.unwrap();
    assert_eq!((info.columns, info.rows, info.count), (10, 10, 720));
    assert_eq!(
        client.trickplay_sheet(info.clone(), 3).await.unwrap(),
        vec![1, 2, 3]
    );
    assert!(client.trickplay_sheet(info, 99).await.is_err());
    for id in ["none", "null", "gone"] {
        assert_eq!(client.trickplay(id.into(), None).await, None, "{id}");
    }
    let _ = std::fs::remove_dir_all(dir);
}

/// Answers `body` to a GET on `path_`.
async fn mount_get(server: &wiremock::MockServer, path_: &str, status: u16, body: &str) {
    use wiremock::matchers::{method, path};
    wiremock::Mock::given(method("GET"))
        .and(path(path_))
        .respond_with(wiremock::ResponseTemplate::new(status).set_body_string(body))
        .mount(server)
        .await;
}

#[tokio::test]
async fn similar_items_never_include_the_item_itself() {
    let server = wiremock::MockServer::start().await;
    mount_get(
        &server,
        "/Items/film/Similar",
        200,
        r#"{"Items":[{"Id":"film","Name":"Itself"},{"Id":"other","Name":"Other","Type":"Movie"}],"TotalRecordCount":2}"#,
    )
    .await;
    let (client, dir) = client_of(&server);
    let items = client.similar_items("film".into(), 12).await.unwrap();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].id, "other");
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn extras_keep_what_works_and_only_open_web_pages() {
    let server = wiremock::MockServer::start().await;
    mount_get(
        &server,
        "/Items/film/LocalTrailers",
        200,
        r#"[{"Id":"t1","Name":"Trailer 1","Type":"Trailer","ExtraType":"Trailer","RunTimeTicks":1200000000}]"#,
    )
    .await;
    // The bonuses fail: the trailers must still arrive.
    mount_get(&server, "/Items/film/SpecialFeatures", 500, "").await;
    mount_get(
        &server,
        "/Items",
        200,
        r#"{"Items":[{"Id":"film","RemoteTrailers":[
            {"Url":"https://videos.example.com/watch?v=abc","Name":"Official"},
            {"Url":"file:///etc/passwd","Name":"No"},{"Url":"smb://nas/x"},{"Url":null},
            {"Url":"http://example.com/t","Name":" "}]}]}"#,
    )
    .await;
    let (client, dir) = client_of(&server);
    let extras = client.item_extras("film".into()).await.unwrap();
    assert_eq!(extras.trailers.len(), 1);
    assert_eq!(extras.trailers[0].item.id, "t1");
    assert_eq!(extras.trailers[0].kind.as_deref(), Some("Trailer"));
    assert!(extras.features.is_empty());
    assert!(!extras.is_complete, "the bonuses must be asked for again");
    let links: Vec<_> = extras
        .trailer_links
        .iter()
        .map(|l| l.url.as_str())
        .collect();
    assert_eq!(
        links,
        [
            "https://videos.example.com/watch?v=abc",
            "http://example.com/t"
        ]
    );
    assert_eq!(extras.trailer_links[0].name.as_deref(), Some("Official"));
    assert_eq!(extras.trailer_links[1].name, None);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn extras_read_the_bonuses_and_their_images() {
    let server = wiremock::MockServer::start().await;
    mount_get(&server, "/Items/film/LocalTrailers", 200, "[]").await;
    mount_get(
        &server,
        "/Items/film/SpecialFeatures",
        200,
        r#"[{"Id":"s1","Name":"The set","Type":"Video","ExtraType":"BehindTheScenes",
             "ImageTags":{"Primary":"tag"},"ImageBlurHashes":{"Primary":{"tag":"HASH"}}}]"#,
    )
    .await;
    mount_get(&server, "/Items", 200, r#"{"Items":[{"Id":"film"}]}"#).await;
    let (client, dir) = client_of(&server);
    let extras = client.item_extras("film".into()).await.unwrap();
    assert!(extras.is_complete);
    assert_eq!(extras.features[0].kind.as_deref(), Some("BehindTheScenes"));
    assert_eq!(extras.features[0].item.image_tags[0].tag, "tag");
    assert_eq!(
        extras.features[0].item.primary_blur_hash.as_deref(),
        Some("HASH")
    );
    assert!(extras.trailer_links.is_empty());
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn extras_pass_a_refused_session_on() {
    let paths = [
        "/Items/film/LocalTrailers",
        "/Items/film/SpecialFeatures",
        "/Items",
    ];
    for refused in paths {
        let server = wiremock::MockServer::start().await;
        for path in paths {
            let body = if path == "/Items" {
                r#"{"Items":[]}"#
            } else {
                "[]"
            };
            mount_get(&server, path, if path == refused { 401 } else { 200 }, body).await;
        }
        let (client, dir) = client_of(&server);
        assert!(
            matches!(
                client.item_extras("film".into()).await,
                Err(JellyfinError::Unauthorized)
            ),
            "{refused}"
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}

#[tokio::test]
async fn the_files_of_an_item_are_listed_with_the_default_one_first() {
    let server = wiremock::MockServer::start().await;
    mount_get(
        &server,
        "/Items",
        200,
        r#"{"Items":[{"Id":"film","MediaSources":[
            {"Id":"uhd","Name":"2160p","Container":"mkv","Size":48000000000,"Bitrate":60000000,"RunTimeTicks":72000000000,
             "MediaStreams":[{"Type":"Video","Codec":"hevc","Width":3840,"Height":2160,"VideoRangeType":"HDR10"},
                             {"Type":"Audio","Codec":"truehd","Language":"eng","Channels":8},
                             {"Type":"Subtitle","Codec":"subrip","Language":"fre","IsExternal":true}]},
            {"Id":"hd","Name":" ","Size":0,"MediaStreams":[{"Type":"Video","Codec":"h264","Width":1920,"Height":1080}]}]}]}"#,
    )
    .await;
    let (client, dir) = client_of(&server);
    let versions = client.media_versions("film".into()).await.unwrap();
    assert_eq!(versions.len(), 2);
    assert_eq!(versions[0].id, "uhd");
    assert_eq!(versions[0].name.as_deref(), Some("2160p"));
    assert_eq!(versions[0].size_bytes, Some(48_000_000_000));
    assert_eq!(versions[0].info.video_range.as_deref(), Some("HDR10"));
    assert_eq!(versions[0].info.audio.len(), 1);
    assert!(versions[0].info.subtitles[0].is_external);
    assert_eq!(
        (versions[1].name.clone(), versions[1].size_bytes),
        (None, None)
    );
    // The description of the item is that of its default file.
    let info = client.media_info("film".into()).await.unwrap();
    assert_eq!(info, versions[0].info);
    let _ = std::fs::remove_dir_all(dir);
}

#[test]
fn a_chosen_version_is_in_the_stream_address() {
    let (client, dir) = client("srv1", "user1");
    let chosen = client.stream_url("film", Some("a1b2".into()));
    assert!(chosen.ends_with("/Videos/film/stream?static=true&mediaSourceId=a1b2"));
    let odd = client.stream_url("film", Some("a&x=/../1".into()));
    assert!(odd.ends_with("&mediaSourceId=ax1"), "{odd}");
    let plugin = client.stream_url("film", Some("mediasource_a1".into()));
    assert!(
        plugin.ends_with("&mediaSourceId=mediasource_a1"),
        "{plugin}"
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn subtitles_and_pictures_are_those_of_the_chosen_version() {
    let server = wiremock::MockServer::start().await;
    let tile = r#""Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":9,"Interval":10000"#;
    mount_get(
        &server,
        "/Items/film",
        200,
        r#"{"MediaSources":[
            {"Id":"uhd","MediaStreams":[{"Type":"Subtitle","Index":5,"Codec":"subrip","IsExternal":true}]},
            {"Id":"hd","MediaStreams":[{"Type":"Subtitle","Index":2,"Codec":"ass","IsExternal":true}]}]}"#,
    )
    .await;
    mount_get(
        &server,
        "/Items",
        200,
        &format!(
            r#"{{"Items":[{{"Id":"film","MediaSources":[{{"Id":"uhd"}},{{"Id":"hd"}}],
                "Trickplay":{{"uhd":{{"320":{{{tile}}}}},"hd":{{"320":{{{tile}}}}}}}}}]}}"#
        ),
    )
    .await;
    let (client, dir) = client_of(&server);
    let subtitle = |source: Option<&str>| {
        let source = source.map(str::to_string);
        let client = &client;
        async move { client.external_subtitles("film", source).await.unwrap() }
    };
    assert!(
        subtitle(None).await[0]
            .url
            .contains("/film/uhd/Subtitles/5/")
    );
    assert!(
        subtitle(Some("hd")).await[0]
            .url
            .contains("/film/hd/Subtitles/2/Stream.ass")
    );
    assert!(subtitle(Some("gone")).await.is_empty());

    let pictures =
        |source: Option<&str>| client.trickplay("film".into(), source.map(str::to_string));
    assert_eq!(
        pictures(None).await.unwrap().source_id,
        "uhd",
        "the file played by default"
    );
    assert_eq!(pictures(Some("hd")).await.unwrap().source_id, "hd");
    assert!(pictures(Some("gone")).await.is_none());
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn reports_say_which_file_is_played_and_how() {
    use wiremock::matchers::{body_partial_json, method, path};
    use wiremock::{Mock, ResponseTemplate};
    let server = wiremock::MockServer::start().await;
    for (path_, body) in [
        (
            "/Sessions/Playing",
            serde_json::json!({"ItemId":"film","MediaSourceId":"hd","PlaySessionId":"s1","PlayMethod":"Transcode","PositionTicks":7}),
        ),
        (
            "/Sessions/Playing/Progress",
            serde_json::json!({"MediaSourceId":"hd","IsPaused":true,"PlayMethod":"DirectStream"}),
        ),
        (
            "/Sessions/Playing/Stopped",
            serde_json::json!({"ItemId":"film","PositionTicks":9}),
        ),
    ] {
        Mock::given(method("POST"))
            .and(path(path_))
            .and(body_partial_json(body))
            .respond_with(ResponseTemplate::new(204))
            .expect(1)
            .mount(&server)
            .await;
    }
    let (client, dir) = client_of(&server);
    let target = |method, source: Option<&str>| PlaybackTarget {
        item_id: "film".into(),
        source_id: source.map(str::to_string),
        session_id: source.map(|_| "s1".to_string()),
        method,
    };
    let converted = target(PlayMethod::Transcode, Some("hd"));
    client.report_playback_start(converted, 7).await.unwrap();
    let repackaged = target(PlayMethod::DirectStream, Some("hd"));
    client
        .report_playback_progress(repackaged, 8, true)
        .await
        .unwrap();
    client
        .report_playback_stopped(target(PlayMethod::DirectPlay, None), 9)
        .await
        .unwrap();
    // Without a chosen file, the server is told nothing about it (an empty value would be refused).
    let last = server.received_requests().await.unwrap().pop().unwrap();
    let body: serde_json::Value = serde_json::from_slice(&last.body).unwrap();
    assert!(body.get("MediaSourceId").is_none() && body.get("PlaySessionId").is_none());
    let _ = std::fs::remove_dir_all(dir);
}

/// Server that answers `body` to a negotiation, and keeps the requests.
async fn negotiation(body: &str) -> (wiremock::MockServer, JellyfinClient, PathBuf) {
    use wiremock::matchers::{method, path};
    let server = wiremock::MockServer::start().await;
    wiremock::Mock::given(method("POST"))
        .and(path("/Items/film/PlaybackInfo"))
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_string(body))
        .mount(&server)
        .await;
    let (client, dir) = client_of(&server);
    (server, client, dir)
}

fn conversion() -> ConversionRequest {
    ConversionRequest {
        item_id: "film".into(),
        source_id: Some("hd".into()),
        audio_index: Some(2),
        max_bitrate: None,
        max_width: None,
        allow_direct_play: false,
        allow_copy: true,
    }
}

const CONVERTED: &str = r#"{"PlaySessionId":"s1","MediaSources":[
    {"Id":"uhd","SupportsDirectPlay":true},
    {"Id":"hd","SupportsDirectPlay":false,"SupportsTranscoding":true,"DefaultAudioStreamIndex":1,
     "TranscodingUrl":"/videos/film/master.m3u8?MediaSourceId=hd&ApiKey=token&TranscodeReasons=DirectPlayError",
     "MediaStreams":[
        {"Type":"Audio","Index":1},
        {"Type":"Subtitle","Language":"fre","DisplayTitle":"French - SRT","DeliveryMethod":"External",
         "DeliveryUrl":"/Videos/film/hd/Subtitles/3/0/Stream.srt?ApiKey=token"},
        {"Type":"Subtitle","Language":"eng","DeliveryMethod":"Encode"},
        {"Type":"Subtitle","Language":"ger","DeliveryMethod":"External","DeliveryUrl":"https://elsewhere.example.com/a.srt"}]}]}"#;

#[tokio::test]
async fn a_conversion_gives_a_stream_its_session_and_its_subtitles() {
    let (server, client, dir) = negotiation(CONVERTED).await;
    let stream = client.negotiate_playback(conversion()).await.unwrap();
    assert_eq!(
        stream.method,
        PlayMethod::DirectStream,
        "the picture is kept"
    );
    assert!(
        stream
            .url
            .starts_with(&format!("{}/videos/film/master.m3u8?", server.uri()))
    );
    assert_eq!(
        (stream.session_id.as_str(), stream.source_id.as_str()),
        ("s1", "hd")
    );
    assert_eq!(stream.audio_index, Some(2), "the one asked for");
    assert_eq!(
        stream.subtitles.len(),
        1,
        "neither the burnt-in one nor the one of another server"
    );
    assert_eq!(stream.subtitles[0].language.as_deref(), Some("fre"));

    let sent = server.received_requests().await.unwrap().pop().unwrap();
    let body: serde_json::Value = serde_json::from_slice(&sent.body).unwrap();
    assert_eq!(body["EnableDirectPlay"], false);
    assert_eq!(body["AllowVideoStreamCopy"], true);
    assert_eq!(body["MediaSourceId"], "hd");
    assert_eq!(body["AudioStreamIndex"], 2);
    assert_eq!(body["SubtitleStreamIndex"], -1);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn without_a_file_the_server_chooses_the_sound_track() {
    let answer = CONVERTED.replace(r#"{"Id":"uhd","SupportsDirectPlay":true},"#, "");
    let (server, client, dir) = negotiation(&answer).await;
    let mut request = conversion();
    request.source_id = None;
    let stream = client.negotiate_playback(request).await.unwrap();
    assert_eq!(stream.source_id, "hd");
    assert_eq!(stream.audio_index, Some(1), "the one of the server");
    let sent = server.received_requests().await.unwrap().pop().unwrap();
    let body: serde_json::Value = serde_json::from_slice(&sent.body).unwrap();
    assert!(body.get("AudioStreamIndex").is_none() && body.get("MediaSourceId").is_none());
    let _ = std::fs::remove_dir_all(dir);
}

/// A connection lost in the middle of the answer is a network failure, not an unreadable answer: the message shown to
/// the user depends on it.
#[tokio::test]
async fn a_negotiation_tells_a_lost_connection_from_a_wrong_answer() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut buffer = [0u8; 8192];
        let _ = socket.read(&mut buffer).await;
        let cut = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 5000\r\n\r\n{\"PlaySessionId\":";
        let _ = socket.write_all(cut.as_bytes()).await;
        let _ = socket.shutdown().await;
    });
    let (client, dir) = client("srv-http", "user-http");
    client.set_server_url(&format!("http://127.0.0.1:{port}"));
    let lost = client.negotiate_playback(conversion()).await;
    assert!(
        matches!(lost, Err(JellyfinError::Network(_))),
        "{:?}",
        lost.err()
    );
    let _ = std::fs::remove_dir_all(dir);

    let (_server, client, dir) = negotiation("<html>hotel Wi-Fi</html>").await;
    let wrong = client.negotiate_playback(conversion()).await;
    assert!(
        matches!(wrong, Err(JellyfinError::Decode(_))),
        "{:?}",
        wrong.err()
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn a_file_within_the_limits_is_played_as_it_is() {
    let (_server, client, dir) = negotiation(CONVERTED).await;
    let mut request = conversion();
    request.source_id = Some("uhd".into());
    request.allow_direct_play = true;
    let stream = client.negotiate_playback(request).await.unwrap();
    assert_eq!(stream.method, PlayMethod::DirectPlay);
    assert!(stream.url.is_empty());
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn a_refused_conversion_says_why() {
    for (answer, forbidden) in [
        (
            r#"{"PlaySessionId":"s","MediaSources":[{"Id":"hd","SupportsTranscoding":false}]}"#,
            true,
        ),
        (r#"{"ErrorCode":"NotAllowed"}"#, true),
        (r#"{"ErrorCode":"NoCompatibleStream"}"#, false),
        (r#"{"PlaySessionId":"s","MediaSources":[]}"#, false),
    ] {
        let (_server, client, dir) = negotiation(answer).await;
        let error = client.negotiate_playback(conversion()).await.err().unwrap();
        assert_eq!(
            matches!(error, JellyfinError::Forbidden(_)),
            forbidden,
            "{answer}: {error}"
        );
        assert_eq!(
            matches!(error, JellyfinError::NotFound(_)),
            !forbidden,
            "{answer}: {error}"
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}

#[tokio::test]
async fn an_abandoned_conversion_is_stopped_for_this_device_only() {
    use wiremock::matchers::{method, path, query_param};
    let server = wiremock::MockServer::start().await;
    let (client, dir) = client_of(&server);
    wiremock::Mock::given(method("DELETE"))
        .and(path("/Videos/ActiveEncodings"))
        .and(query_param("deviceId", client.device_id.as_str()))
        .and(query_param("playSessionId", "s1"))
        .respond_with(wiremock::ResponseTemplate::new(204))
        .expect(1)
        .mount(&server)
        .await;
    client.stop_conversion("s1".into()).await;
    let _ = std::fs::remove_dir_all(dir);
}

/// Expects one request with this method, path and query (in full), and answers `status` and `body`.
async fn expect_request(
    server: &wiremock::MockServer,
    verb: &str,
    path_: &str,
    query: &[(&str, &str)],
    status: u16,
    body: &str,
) {
    use wiremock::matchers::{method, path, query_param};
    let mut mock = wiremock::Mock::given(method(verb)).and(path(path_));
    for (name, value) in query {
        mock = mock.and(query_param(*name, *value));
    }
    mock.respond_with(wiremock::ResponseTemplate::new(status).set_body_string(body))
        .expect(1)
        .mount(server)
        .await;
}

fn ids(list: &[&str]) -> Vec<String> {
    list.iter().map(|id| id.to_string()).collect()
}

#[tokio::test]
async fn a_playlist_is_read_in_its_order_with_its_entries() {
    let server = wiremock::MockServer::start().await;
    expect_request(
        &server,
        "GET",
        "/Playlists/p1/Items",
        &[("userId", "user-http")],
        200,
        r#"{"Items":[{"Id":"b","Name":"B","Type":"Movie","PlaylistItemId":"e2","ImageTags":{"Primary":"t"}},
                     {"Id":"a","Name":"A","Type":"Episode","PlaylistItemId":"e1"}],"TotalRecordCount":2}"#,
    )
    .await;
    expect_request(
        &server,
        "GET",
        "/Items",
        &[("includeItemTypes", "Playlist"), ("recursive", "true")],
        200,
        r#"{"Items":[{"Id":"p1","Name":"Halloween","Type":"Playlist"}]}"#,
    )
    .await;
    let (client, dir) = client_of(&server);
    let entries = client.playlist_entries("p1".into(), None).await.unwrap();
    let read: Vec<_> = entries
        .iter()
        .map(|e| (e.item.id.as_str(), e.entry_id.as_str()))
        .collect();
    assert_eq!(read, [("b", "e2"), ("a", "e1")]);
    assert_eq!(entries[0].item.image_tags[0].tag, "t");
    assert_eq!(client.playlists().await.unwrap()[0].name, "Halloween");
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn a_playlist_is_created_private_and_changed() {
    use wiremock::matchers::{body_partial_json, method, path};
    let server = wiremock::MockServer::start().await;
    wiremock::Mock::given(method("POST"))
        .and(path("/Playlists"))
        .and(body_partial_json(serde_json::json!({
            "Name": "Halloween", "Ids": ["a", "b"], "UserId": "user-http", "IsPublic": false
        })))
        .respond_with(wiremock::ResponseTemplate::new(200).set_body_string(r#"{"Id":"p1"}"#))
        .expect(1)
        .mount(&server)
        .await;
    wiremock::Mock::given(method("POST"))
        .and(path("/Playlists/p1"))
        .and(body_partial_json(serde_json::json!({ "Name": "New name" })))
        .respond_with(wiremock::ResponseTemplate::new(204))
        .expect(1)
        .mount(&server)
        .await;
    let items = "/Playlists/p1/Items";
    let add = [("ids", "c,d"), ("userId", "user-http")];
    expect_request(&server, "POST", items, &add, 204, "").await;
    expect_request(&server, "DELETE", items, &[("entryIds", "e1,e2")], 204, "").await;
    expect_request(
        &server,
        "POST",
        "/Playlists/p1/Items/e3/Move/0",
        &[],
        204,
        "",
    )
    .await;

    let (client, dir) = client_of(&server);
    let id = client
        .create_playlist(" Halloween ".into(), ids(&["a", "b"]))
        .await
        .unwrap();
    assert_eq!(id, "p1");
    client
        .add_to_playlist(id.clone(), ids(&["c", "d"]))
        .await
        .unwrap();
    client
        .remove_from_playlist(id.clone(), ids(&["e1", "e2"]))
        .await
        .unwrap();
    client
        .move_in_playlist(id.clone(), "e3".into(), 0)
        .await
        .unwrap();
    client
        .rename_playlist(id.clone(), "New name".into())
        .await
        .unwrap();
    for name in ["", "   "] {
        assert!(client.create_playlist(name.into(), vec![]).await.is_err());
        assert!(
            client
                .rename_playlist(id.clone(), name.into())
                .await
                .is_err()
        );
    }
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn the_right_to_change_a_playlist() {
    for (status, body, expected) in [
        (200, r#"{"UserId":"user-http","CanEdit":true}"#, true),
        (200, r#"{"UserId":"user-http","CanEdit":false}"#, false),
        (403, "", false),
        (404, "User permissions not found", false),
        (404, "\"Playlist not found\"", false), // deleted since
        (404, "", true),                        // a server too old for this question
    ] {
        let server = wiremock::MockServer::start().await;
        mount_get(&server, "/Playlists/p1/Users/user-http", status, body).await;
        let (client, dir) = client_of(&server);
        let answer = client.can_edit_playlist("p1".into()).await.unwrap();
        assert_eq!(answer, expected, "{status} {body}");
        let _ = std::fs::remove_dir_all(dir);
    }
}

/// The server deletes anything at the same address, the files of a film included.
#[tokio::test]
async fn only_a_playlist_can_be_deleted() {
    let server = wiremock::MockServer::start().await;
    for (id, kind) in [
        ("film", "Movie"),
        ("mine", "Playlist"),
        ("other", "Playlist"),
    ] {
        let body = format!(r#"{{"Items":[{{"Id":"{id}","Name":"x","Type":"{kind}"}}]}}"#);
        expect_request(&server, "GET", "/Items", &[("ids", id)], 200, &body).await;
    }
    expect_request(&server, "DELETE", "/Items/mine", &[], 204, "").await;
    expect_request(
        &server,
        "DELETE",
        "/Items/other",
        &[],
        401,
        "Unauthorized access",
    )
    .await;
    let (client, dir) = client_of(&server);
    assert!(client.delete_playlist("film".into()).await.is_err());
    client.delete_playlist("mine".into()).await.unwrap();
    assert!(
        matches!(
            client.delete_playlist("other".into()).await,
            Err(JellyfinError::Forbidden(_))
        ),
        "never taken for an expired session"
    );
    let asked = server.received_requests().await.unwrap();
    assert!(
        !asked
            .iter()
            .any(|r| r.method.as_str() == "DELETE" && r.url.path() == "/Items/film")
    );
    let _ = std::fs::remove_dir_all(dir);
}

/// Never a library, nor all that a person or a genre groups: the server would take their files as well.
#[tokio::test]
async fn only_a_title_can_be_deleted_from_the_server() {
    let server = wiremock::MockServer::start().await;
    for (id, kind, can_delete) in [
        ("film", "Movie", true),
        ("kept", "Movie", false),
        ("library", "CollectionFolder", true),
        ("artist", "MusicArtist", true),
        ("gone", "", false),
    ] {
        let body = if kind.is_empty() {
            r#"{"Items":[]}"#.to_string()
        } else {
            format!(
                r#"{{"Items":[{{"Id":"{id}","Name":"x","Type":"{kind}","CanDelete":{can_delete}}}]}}"#
            )
        };
        // Once for the right, and once more before the deletion.
        let right = [("ids", id), ("fields", "CanDelete")];
        expect_request(&server, "GET", "/Items", &right, 200, &body).await;
        expect_request(&server, "GET", "/Items", &[("ids", id)], 200, &body).await;
    }
    expect_request(&server, "DELETE", "/Items/film", &[], 204, "").await;
    expect_request(
        &server,
        "DELETE",
        "/Items/kept",
        &[],
        401,
        "Unauthorized access",
    )
    .await;
    let (client, dir) = client_of(&server);
    for (id, expected) in [
        ("film", true),
        ("kept", false),
        ("library", false),
        ("artist", false),
        ("gone", false),
    ] {
        assert_eq!(
            client.can_delete(id.into()).await.unwrap(),
            expected,
            "{id}"
        );
    }
    client.delete_item("film".into()).await.unwrap();
    assert!(
        matches!(
            client.delete_item("kept".into()).await,
            Err(JellyfinError::Forbidden(_))
        ),
        "never taken for an expired session"
    );
    for id in ["library", "artist", "gone"] {
        assert!(client.delete_item(id.into()).await.is_err(), "{id}");
    }
    let asked = server.received_requests().await.unwrap();
    let deleted: Vec<_> = asked
        .iter()
        .filter(|r| r.method.as_str() == "DELETE")
        .map(|r| r.url.path())
        .collect();
    assert_eq!(deleted, ["/Items/film", "/Items/kept"]);
    let _ = std::fs::remove_dir_all(dir);
}

/// The server does not say when a series was last watched: its last episode played does.
#[tokio::test]
async fn the_next_episodes_know_when_their_series_was_watched() {
    let server = wiremock::MockServer::start().await;
    let next = r#"{"Items":[
        {"Id":"b2","Name":"B2","Type":"Episode","SeriesId":"b","UserData":{"Played":false}},
        {"Id":"c2","Name":"C2","Type":"Episode","SeriesId":"c","UserData":{"Played":false}}]}"#;
    let watched = r#"{"Items":[
        {"Id":"b1","Name":"B1","Type":"Episode","SeriesId":"b","UserData":{"Played":true,"LastPlayedDate":"2027-01-01T20:00:00Z"}},
        {"Id":"b0","Name":"B0","Type":"Episode","SeriesId":"b","UserData":{"Played":true,"LastPlayedDate":"2026-12-01T20:00:00Z"}}]}"#;
    expect_request(
        &server,
        "GET",
        "/UserItems/Resume",
        &[],
        200,
        r#"{"Items":[]}"#,
    )
    .await;
    expect_request(&server, "GET", "/Shows/NextUp", &[], 200, next).await;
    expect_request(&server, "GET", "/Items/Latest", &[], 200, "[]").await;
    expect_request(
        &server,
        "GET",
        "/Items",
        &[("filters", "IsPlayed")],
        200,
        watched,
    )
    .await;
    let (client, dir) = client_of(&server);
    let dates: Vec<_> = client
        .home()
        .await
        .unwrap()
        .next_up
        .into_iter()
        .map(|e| e.user_data.unwrap().last_played_date)
        .collect();
    assert_eq!(dates, [Some("2027-01-01T20:00:00Z".to_string()), None]);
    let _ = std::fs::remove_dir_all(dir);

    // Without this answer, the home is complete all the same.
    let server = wiremock::MockServer::start().await;
    expect_request(
        &server,
        "GET",
        "/UserItems/Resume",
        &[],
        200,
        r#"{"Items":[]}"#,
    )
    .await;
    expect_request(&server, "GET", "/Shows/NextUp", &[], 200, next).await;
    expect_request(&server, "GET", "/Items/Latest", &[], 200, "[]").await;
    expect_request(&server, "GET", "/Items", &[], 500, "").await;
    let (client, dir) = client_of(&server);
    assert_eq!(client.home().await.unwrap().next_up.len(), 2);
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn collections_are_changed_with_the_right_to_do_it() {
    let server = wiremock::MockServer::start().await;
    let items = "/Collections/c1/Items";
    let create = [("name", "Saga"), ("ids", "a,b")];
    expect_request(
        &server,
        "POST",
        "/Collections",
        &create,
        200,
        r#"{"Id":"c1"}"#,
    )
    .await;
    expect_request(&server, "POST", items, &[("ids", "c")], 204, "").await;
    expect_request(&server, "DELETE", items, &[("ids", "a")], 204, "").await;
    let (client, dir) = client_of(&server);
    let id = client
        .create_collection("Saga".into(), ids(&["a", "b"]))
        .await
        .unwrap();
    client
        .add_to_collection(id.clone(), ids(&["c"]))
        .await
        .unwrap();
    client
        .remove_from_collection(id, ids(&["a"]))
        .await
        .unwrap();
    let _ = std::fs::remove_dir_all(dir);

    for (policy, expected) in [
        (r#"{"EnableCollectionManagement":true}"#, true),
        (r#"{"IsAdministrator":true}"#, true),
        (r#"{}"#, false),
    ] {
        let server = wiremock::MockServer::start().await;
        mount_get(
            &server,
            "/Users/Me",
            200,
            &format!(r#"{{"Policy":{policy}}}"#),
        )
        .await;
        let (client, dir) = client_of(&server);
        assert_eq!(
            client.list_rights().await.unwrap().collections,
            expected,
            "{policy}"
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}

#[tokio::test]
async fn the_picture_of_a_playlist_reads_a_few_titles_only() {
    let server = wiremock::MockServer::start().await;
    let query = [("limit", "12"), ("userId", "user-http")];
    let path = "/Playlists/p1/Items";
    expect_request(&server, "GET", path, &query, 200, r#"{"Items":[]}"#).await;
    let (client, dir) = client_of(&server);
    client
        .playlist_entries("p1".into(), Some(12))
        .await
        .unwrap();
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn only_an_administrator_changes_the_pictures() {
    use wiremock::matchers::{body_string, header, method, path};
    let server = wiremock::MockServer::start().await;
    let policy = r#"{"Policy":{"EnableCollectionManagement":true}}"#;
    mount_get(&server, "/Users/Me", 200, policy).await;
    wiremock::Mock::given(method("POST"))
        .and(path("/Items/p1/Images/Primary"))
        .and(header("Content-Type", "image/jpeg"))
        .and(body_string("aGVsbG8="))
        .respond_with(wiremock::ResponseTemplate::new(204))
        .expect(1)
        .mount(&server)
        .await;
    let picture = "/Items/p1/Images/Primary";
    expect_request(&server, "DELETE", picture, &[], 204, "").await;
    // The new picture of the server is a bonus: its failure is not one of the removal.
    expect_request(&server, "POST", "/Items/p1/Refresh", &[], 500, "").await;
    let (client, dir) = client_of(&server);
    let rights = client.list_rights().await.unwrap();
    assert!(rights.collections && !rights.pictures);
    let sent = client.set_playlist_picture("p1".into(), "aGVsbG8=".into());
    sent.await.unwrap();
    client.remove_playlist_picture("p1".into()).await.unwrap();
    let _ = std::fs::remove_dir_all(dir);
}

// ── Subtitles from the web ──

#[tokio::test]
async fn subtitles_found_on_the_web_come_best_first() {
    let server = wiremock::MockServer::start().await;
    expect_request(
        &server,
        "GET",
        "/Items/film/RemoteSearch/Subtitles/fre",
        &[],
        200,
        r#"[{"Id":"p_1","Name":" Popular ","ProviderName":"Open Subtitles","DownloadCount":900,"CommunityRating":0},
            {"Id":"p_2","Name":"Machine","DownloadCount":5000,"AiTranslated":true},
            {"Id":"p_3","Name":"Exact","IsHashMatch":true,"HearingImpaired":true,"CommunityRating":8.5},
            {"Id":"p_4"}]"#,
    )
    .await;
    let (client, dir) = client_of(&server);
    let found = client
        .search_online_subtitles("film".into(), "fr".into())
        .await
        .unwrap();
    let ids: Vec<_> = found.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["p_3", "p_1", "p_4", "p_2"]);
    assert!(found[0].is_hearing_impaired && found[0].rating == Some(8.5));
    assert_eq!(
        (found[1].name.as_str(), found[1].rating),
        ("Popular", None),
        "0 means that nobody voted"
    );
    let _ = std::fs::remove_dir_all(dir);
}

/// The identifier comes from another site: it stays one part of the address.
#[tokio::test]
async fn an_odd_subtitle_identifier_does_not_change_the_address() {
    let server = wiremock::MockServer::start().await;
    wiremock::Mock::given(wiremock::matchers::method("POST"))
        .respond_with(wiremock::ResponseTemplate::new(204))
        .mount(&server)
        .await;
    let (client, dir) = client_of(&server);
    client
        .download_online_subtitle("film".into(), "p_../../Users?x=1#y".into())
        .await
        .unwrap();
    let sent = server.received_requests().await.unwrap().pop().unwrap();
    assert_eq!(
        sent.url.path(),
        "/Items/film/RemoteSearch/Subtitles/p_..%2F..%2FUsers%3Fx=1%23y"
    );
    assert!(sent.url.query().is_none());
    for odd in ["", ".", ".."] {
        let refused = client
            .download_online_subtitle("film".into(), odd.into())
            .await;
        assert!(
            matches!(refused, Err(JellyfinError::InvalidInput(_))),
            "{odd:?}"
        );
    }
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn hdr_films_are_found_page_after_page() {
    let server = wiremock::MockServer::start().await;
    let film = |n: usize, range: &str| {
        // The second file decides here.
        format!(
            r#"{{"Id":"f{n}","MediaSources":[{{"MediaStreams":null}},{{"MediaStreams":[{{"Type":"Audio"}},{{"Type":"Video","VideoRange":"{range}"}}]}}]}}"#
        )
    };
    let first: Vec<_> = (0..200)
        .map(|n| film(n, if n == 7 { "HDR" } else { "SDR" }))
        .collect();
    let first = format!(r#"{{"Items":[{}]}}"#, first.join(","));
    let last = format!(r#"{{"Items":[{},{{"Id":"empty"}}]}}"#, film(200, "HDR"));
    for (start, body) in [("0", &first), ("200", &last)] {
        let query = [("startIndex", start), ("parentId", "lib")];
        expect_request(&server, "GET", "/Items", &query, 200, body).await;
    }
    let (client, dir) = client_of(&server);
    let found = client.hdr_movie_ids(Some("lib".into())).await.unwrap();
    assert_eq!(found, ["f7", "f200"]);
    let _ = std::fs::remove_dir_all(dir);
}

// ── Music ──

#[tokio::test]
async fn lyrics_follow_the_song_or_not() {
    let server = wiremock::MockServer::start().await;
    mount_get(
        &server,
        "/Audio/timed/Lyrics",
        200,
        r#"{"Metadata":{"Offset":-5000000},"Lyrics":[{"Text":" One ","Start":25000000},{"Text":"","Start":0},{"Text":"Two","Start":60000000}]}"#,
    )
    .await;
    mount_get(
        &server,
        "/Audio/plain/Lyrics",
        200,
        r#"{"Metadata":{},"Lyrics":[{"Text":"One"},{"Text":"Two"}]}"#,
    )
    .await;
    mount_get(&server, "/Audio/none/Lyrics", 404, "").await;
    mount_get(&server, "/Audio/broken/Lyrics", 500, "").await;
    let (client, dir) = client_of(&server);
    let timed = client.lyrics("timed".into()).await.unwrap();
    assert_eq!(timed[0].text, "One");
    assert_eq!(
        timed.iter().map(|l| l.start_seconds).collect::<Vec<_>>(),
        [Some(2.0), Some(0.0), Some(5.5)],
        "the offset of the file, never before the start"
    );
    let plain = client.lyrics("plain".into()).await.unwrap();
    assert!(plain.iter().all(|l| l.start_seconds.is_none()));
    assert!(client.lyrics("none".into()).await.unwrap().is_empty());
    assert!(
        client.lyrics("broken".into()).await.is_err(),
        "not \"no lyrics\""
    );
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn a_mix_comes_with_the_level_of_its_songs() {
    let server = wiremock::MockServer::start().await;
    let query = [("userId", "user-http"), ("limit", "300")];
    let body = r#"{"Items":[{"Id":"s","Name":"S","Type":"Audio","NormalizationGain":-7.5,"AlbumNormalizationGain":-6.25,"HasLyrics":true}]}"#;
    expect_request(&server, "GET", "/Items/album/InstantMix", &query, 200, body).await;
    let (client, dir) = client_of(&server);
    let mix = client.instant_mix("album".into(), 5000).await.unwrap();
    assert_eq!(
        (
            mix[0].normalization_gain,
            mix[0].album_normalization_gain,
            mix[0].has_lyrics
        ),
        (Some(-7.5), Some(-6.25), Some(true))
    );
    let _ = std::fs::remove_dir_all(dir);
}

// ── Watching together ──

#[tokio::test]
async fn a_group_is_told_what_each_player_does() {
    use wiremock::matchers::{body_json, method, path};
    let server = wiremock::MockServer::start().await;
    let groups = r#"[{"GroupId":"g","GroupName":"Movie night","State":"Idle","Participants":["Ana","Ben"]}]"#;
    mount_get(&server, "/SyncPlay/List", 200, groups).await;
    let (client, dir) = client_of(&server);
    let state = SyncPlayerState {
        entry_id: "e1".into(),
        position_ticks: 50,
        is_playing: true,
        when_ms: 1500,
    };
    let report = serde_json::json!({
        "When": "1970-01-01T00:00:01.500Z", "PositionTicks": 50, "IsPlaying": true, "PlaylistItemId": "e1"
    });
    for (action, body) in [
        ("New", serde_json::json!({"GroupName": "Movie night"})),
        ("Join", serde_json::json!({"GroupId": "g"})),
        (
            "SetNewQueue",
            serde_json::json!({"PlayingQueue": ["a", "b"], "PlayingItemPosition": 1, "StartPositionTicks": 0}),
        ),
        ("Seek", serde_json::json!({"PositionTicks": 70})),
        ("PreviousItem", serde_json::json!({"PlaylistItemId": "e1"})),
        ("Ready", report.clone()),
        ("Buffering", report),
        ("Ping", serde_json::json!({"Ping": 12})),
    ] {
        wiremock::Mock::given(method("POST"))
            .and(path(format!("/SyncPlay/{action}")))
            .and(body_json(body))
            .respond_with(wiremock::ResponseTemplate::new(204))
            .expect(1)
            .mount(&server)
            .await;
    }
    assert_eq!(
        client.sync_groups().await.unwrap()[0].participants,
        ["Ana", "Ben"]
    );
    client
        .sync_create_group(" Movie night ".into())
        .await
        .unwrap();
    client.sync_join_group("g".into()).await.unwrap();
    client
        .sync_set_queue(ids(&["a", "b"]), 1, -5)
        .await
        .unwrap();
    client.sync_seek(70).await.unwrap();
    client.sync_change_item("e1".into(), false).await.unwrap();
    client.sync_report(state.clone(), true).await.unwrap();
    client.sync_report(state, false).await.unwrap();
    client.sync_ping(12).await.unwrap();
    server.verify().await;

    let socket = client.socket_request().unwrap();
    assert!(socket.url.starts_with("ws://") && socket.url.ends_with("/socket"));
    assert!(!socket.url.contains("token"), "only in the header");
    assert!(socket.authorization.contains("Token=\"token\""));
    client.set_server_url("https://example.com/jellyfin");
    assert_eq!(
        client.socket_request().unwrap().url,
        "wss://example.com/jellyfin/socket"
    );
    let _ = std::fs::remove_dir_all(dir);
}

// ── Servers behind a gate ──

/// A hotel Wi-Fi, or a gate without its headers, sends to its sign-in page: what was asked for was not done.
#[tokio::test]
async fn the_page_of_another_server_is_not_a_success() {
    use wiremock::matchers::path;
    use wiremock::{Mock, ResponseTemplate};
    let server = wiremock::MockServer::start().await;
    let portal = wiremock::MockServer::start().await;
    mount_get(&portal, "/sign-in", 200, r#"{"Items":[]}"#).await;
    let answer = |to: String| ResponseTemplate::new(302).insert_header("Location", to.as_str());
    Mock::given(path("/Items/x"))
        .respond_with(answer(format!("{}/sign-in", portal.uri())))
        .mount(&server)
        .await;
    Mock::given(path("/Moved"))
        .respond_with(answer("/Here".into()))
        .mount(&server)
        .await;
    mount_get(&server, "/Here", 200, "{}").await;
    let (client, dir) = client_of(&server);
    let written = client.post("/Items/x", serde_json::json!({})).await;
    assert!(
        matches!(written, Err(JellyfinError::ServerError { code: 302, .. })),
        "{written:?}"
    );
    assert!(portal.received_requests().await.unwrap().is_empty());
    // On the same server, as usual.
    let read: serde_json::Value = client.get_json("/Moved", &[]).await.unwrap();
    assert_eq!(read, serde_json::json!({}));
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn a_code_is_approved_by_the_account() {
    use wiremock::matchers::{method, path, query_param};
    use wiremock::{Mock, ResponseTemplate};
    let server = wiremock::MockServer::start().await;
    let (client, dir) = client_of(&server);
    for (code, answer) in [("123456", "true"), ("000000", "false")] {
        Mock::given(method("POST"))
            .and(path("/QuickConnect/Authorize"))
            .and(query_param("code", code))
            .respond_with(ResponseTemplate::new(200).set_body_raw(answer, "application/json"))
            .mount(&server)
            .await;
    }
    assert!(client.quick_connect_approve("123456").await.is_ok());
    assert!(matches!(
        client.quick_connect_approve("000000").await,
        Err(JellyfinError::Forbidden(_))
    ));
    let _ = std::fs::remove_dir_all(dir);
}

#[tokio::test]
async fn songs_at_random_come_from_the_whole_library() {
    let server = wiremock::MockServer::start().await;
    let query = [
        ("parentId", "music"),
        ("includeItemTypes", "Audio"),
        ("recursive", "true"),
        ("sortBy", "Random"),
        ("limit", "200"),
        ("genres", "Rock & Pop"),
    ];
    let body = r#"{"Items":[{"Id":"s","Name":"S","Type":"Audio"}]}"#;
    expect_request(&server, "GET", "/Items", &query, 200, body).await;
    let (client, dir) = client_of(&server);
    let songs = client
        .random_songs("music".into(), Some("Rock & Pop".into()), 200)
        .await
        .unwrap();
    assert_eq!(songs.len(), 1);
    let _ = std::fs::remove_dir_all(dir);
}

/// Only an administrator may read them. The status is a word, or a number on an older server.
#[tokio::test]
async fn the_plugins_of_the_server_and_their_state() {
    let server = wiremock::MockServer::start().await;
    let body = r#"[{"Name":"Open Subtitles","Status":"Active"},{"Name":"LrcLib Lyrics","Status":"Restart"},
        {"Name":"Old","Status":-1},{"Name":"New","Status":1},{"Name":"Plain"}]"#;
    mount_get(&server, "/Plugins", 200, body).await;
    let (client, dir) = client_of(&server);
    let read: Vec<_> = client
        .plugins()
        .await
        .unwrap()
        .into_iter()
        .map(|p| (p.name, p.state))
        .collect();
    let expected = [
        ("Open Subtitles", PluginState::Active),
        ("LrcLib Lyrics", PluginState::NeedsRestart),
        ("Old", PluginState::Off),
        ("New", PluginState::NeedsRestart),
        ("Plain", PluginState::Active),
    ];
    assert_eq!(read, expected.map(|(n, s)| (n.to_string(), s)));
    let _ = std::fs::remove_dir_all(dir);

    let closed = wiremock::MockServer::start().await;
    mount_get(&closed, "/Plugins", 403, "").await;
    let (client, dir) = client_of(&closed);
    assert!(matches!(
        client.plugins().await,
        Err(JellyfinError::Forbidden(_))
    ));
    let _ = std::fs::remove_dir_all(dir);
}
