//! Watching together ("SyncPlay" in Jellyfin): the requests to the server, its messages, and the sums that keep the
//! players together. The web socket itself belongs to the app.

use super::*;

/// People watching the same thing at the same time.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SyncGroup {
    pub id: String,
    pub name: String,
    pub participants: Vec<String>,
}

/// An item of the queue of a group. The same item can be there twice: `entry_id` tells them apart.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SyncQueueItem {
    pub item_id: String,
    pub entry_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SyncCommandKind {
    Play,
    Pause,
    Seek,
    Stop,
}

/// Message of the server about the group. Times are those of the server, in milliseconds since 1970.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum SyncMessage {
    Joined {
        group: SyncGroup,
    },
    Left,
    PersonJoined {
        name: String,
    },
    PersonLeft {
        name: String,
    },
    /// What is played, by everyone. `is_new`: another item, or another queue, to be opened.
    Queue {
        items: Vec<SyncQueueItem>,
        index: i32,
        start_ticks: i64,
        is_new: bool,
        updated_ms: i64,
    },
    /// To be done at `when_ms`, all together.
    Command {
        kind: SyncCommandKind,
        entry_id: String,
        position_ticks: i64,
        when_ms: i64,
        emitted_ms: i64,
    },
    /// Some players are not ready yet.
    Waiting {
        is_waiting: bool,
    },
    /// The group is gone, or this account may not see what it plays.
    Refused {
        reason: SyncRefusal,
    },
    /// The server closes the connection of an app that says nothing for this long.
    KeepAlive {
        seconds: u32,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SyncRefusal {
    NoSuchGroup,
    NoAccess,
}

/// Clock of the server seen from this Mac.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct ClockSample {
    /// To add to the time of this Mac to have the one of the server.
    pub offset_ms: f64,
    /// Time a request takes to go and come back.
    pub round_trip_ms: f64,
}

/// Address and header of the web socket that brings the messages. The token is in the header, never in the address.
#[derive(Clone, uniffi::Record)]
pub struct SocketRequest {
    pub url: String,
    pub authorization: String,
}

/// What a player tells the group about itself.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SyncPlayerState {
    pub entry_id: String,
    pub position_ticks: i64,
    pub is_playing: bool,
    /// When this was true, in the time of the server.
    pub when_ms: i64,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct GroupInfo {
    group_id: String,
    #[serde(default)]
    group_name: String,
    #[serde(default)]
    participants: Vec<String>,
}

impl From<GroupInfo> for SyncGroup {
    fn from(g: GroupInfo) -> Self {
        Self {
            id: g.group_id,
            name: g.group_name,
            participants: g.participants,
        }
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// Groups that this account may join.
    pub async fn sync_groups(&self) -> Result<Vec<SyncGroup>, JellyfinError> {
        let groups: Vec<GroupInfo> = self.get_json("/SyncPlay/List", &[]).await?;
        Ok(groups.into_iter().map(Into::into).collect())
    }

    pub async fn sync_create_group(&self, name: String) -> Result<(), JellyfinError> {
        self.sync_post("New", serde_json::json!({ "GroupName": name.trim() }))
            .await
    }

    pub async fn sync_join_group(&self, group_id: String) -> Result<(), JellyfinError> {
        self.sync_post("Join", serde_json::json!({ "GroupId": group_id }))
            .await
    }

    pub async fn sync_leave_group(&self) -> Result<(), JellyfinError> {
        self.sync_post("Leave", serde_json::json!({})).await
    }

    /// Everyone opens this queue, at this item and this position.
    pub async fn sync_set_queue(
        &self,
        item_ids: Vec<String>,
        index: u32,
        start_ticks: i64,
    ) -> Result<(), JellyfinError> {
        let body = serde_json::json!({
            "PlayingQueue": item_ids, "PlayingItemPosition": index, "StartPositionTicks": start_ticks.max(0),
        });
        self.sync_post("SetNewQueue", body).await
    }

    pub async fn sync_play(&self) -> Result<(), JellyfinError> {
        self.sync_post("Unpause", serde_json::json!({})).await
    }

    pub async fn sync_pause(&self) -> Result<(), JellyfinError> {
        self.sync_post("Pause", serde_json::json!({})).await
    }

    pub async fn sync_stop(&self) -> Result<(), JellyfinError> {
        self.sync_post("Stop", serde_json::json!({})).await
    }

    pub async fn sync_seek(&self, position_ticks: i64) -> Result<(), JellyfinError> {
        let body = serde_json::json!({ "PositionTicks": position_ticks.max(0) });
        self.sync_post("Seek", body).await
    }

    /// `forward` false: the one before. `entry_id`: the item being played, so that two people asking at the same time
    /// only move once.
    pub async fn sync_change_item(
        &self,
        entry_id: String,
        forward: bool,
    ) -> Result<(), JellyfinError> {
        let action = if forward { "NextItem" } else { "PreviousItem" };
        self.sync_post(action, serde_json::json!({ "PlaylistItemId": entry_id }))
            .await
    }

    /// This player is ready to start, or `is_ready` false: it waits for the network, and the others wait for it.
    pub async fn sync_report(
        &self,
        state: SyncPlayerState,
        is_ready: bool,
    ) -> Result<(), JellyfinError> {
        let body = serde_json::json!({
            "When": iso8601_ms(state.when_ms),
            "PositionTicks": state.position_ticks.max(0),
            "IsPlaying": state.is_playing,
            "PlaylistItemId": state.entry_id,
        });
        self.sync_post(if is_ready { "Ready" } else { "Buffering" }, body)
            .await
    }

    /// True: the group no longer waits for this player, closed by its user.
    pub async fn sync_ignore_wait(&self, ignore: bool) -> Result<(), JellyfinError> {
        self.sync_post("SetIgnoreWait", serde_json::json!({ "IgnoreWait": ignore }))
            .await
    }

    pub async fn sync_ping(&self, one_way_ms: u32) -> Result<(), JellyfinError> {
        self.sync_post("Ping", serde_json::json!({ "Ping": one_way_ms }))
            .await
    }

    /// Compares the clock of the server with this one.
    pub async fn clock_sample(&self) -> Result<ClockSample, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct ServerTime {
            request_reception_time: String,
            response_transmission_time: String,
        }
        // Measured with a clock that is never set again: the one of the Mac can be corrected meanwhile.
        let start = std::time::Instant::now();
        let time: ServerTime = self.get_json("/GetUtcTime", &[]).await?;
        let received = now_ms();
        let sent = received - start.elapsed().as_secs_f64() * 1000.0;
        let read = |text: &str| {
            parse_ms(text).ok_or_else(|| JellyfinError::Decode("time of the server".into()))
        };
        clock_from(
            sent,
            read(&time.request_reception_time)? as f64,
            read(&time.response_transmission_time)? as f64,
            received,
        )
        .ok_or_else(|| JellyfinError::Decode("time of the server".into()))
    }

    pub fn socket_request(&self) -> Result<SocketRequest, JellyfinError> {
        self.user_id()?;
        let server = self.server_url();
        let url = match server.split_once("://") {
            Some(("https", rest)) => format!("wss://{rest}/socket"),
            Some(("http", rest)) => format!("ws://{rest}/socket"),
            _ => return Err(JellyfinError::InvalidInput("server address".into())),
        };
        Ok(SocketRequest {
            url,
            authorization: self.auth_header(),
        })
    }
}

impl JellyfinClient {
    async fn sync_post(&self, action: &str, body: serde_json::Value) -> Result<(), JellyfinError> {
        self.post(&format!("/SyncPlay/{action}"), body).await
    }
}

fn now_ms() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64() * 1000.0)
}

/// The server got the request halfway through the exchange (the usual rule of network clocks). None if its clock was
/// set again meanwhile: it cannot have worked on the request for longer than the exchange, nor for less than nothing.
fn clock_from(
    sent: f64,
    server_received: f64,
    server_sent: f64,
    received: f64,
) -> Option<ClockSample> {
    let (exchange, work) = (received - sent, server_sent - server_received);
    // Its times are whole milliseconds.
    if !(-1.0..=exchange + 1.0).contains(&work) {
        return None;
    }
    Some(ClockSample {
        offset_ms: ((server_received - sent) + (server_sent - received)) / 2.0,
        round_trip_ms: (exchange - work).max(0.0),
    })
}

/// The most reliable of several samples: the fastest exchange, where the doubt is the smallest.
#[uniffi::export]
pub fn best_clock(samples: Vec<ClockSample>) -> Option<ClockSample> {
    samples
        .into_iter()
        .min_by(|a, b| a.round_trip_ms.total_cmp(&b.round_trip_ms))
}

/// "2026-12-31T05:00:01.2345678Z" → milliseconds since 1970.
fn parse_ms(text: &str) -> Option<i64> {
    let text = text.trim();
    let seconds = crate::dates::parse_iso8601_utc(text)?;
    let digits: String = text
        .split_once('.')
        .map(|(_, rest)| rest.chars().take_while(char::is_ascii_digit).collect())
        .unwrap_or_default();
    let thousandths = format!("{digits:0<3}").get(..3)?.parse::<i64>().ok()?;
    seconds.checked_mul(1000)?.checked_add(thousandths)
}

fn iso8601_ms(ms: i64) -> String {
    let whole = crate::dates::format_iso8601_utc(ms.div_euclid(1000));
    let base = whole.trim_end_matches('Z');
    let base = base.split('.').next().unwrap_or(base);
    format!("{base}.{:03}Z", ms.rem_euclid(1000))
}

/// Reads a message of the web socket. None: it is about something else.
#[uniffi::export]
pub fn parse_sync_message(text: String) -> Option<SyncMessage> {
    let message: serde_json::Value = serde_json::from_str(&text).ok()?;
    let data = &message["Data"];
    match message["MessageType"].as_str()? {
        "ForceKeepAlive" => Some(SyncMessage::KeepAlive {
            seconds: u32::try_from(data.as_u64()?).ok()?,
        }),
        "SyncPlayCommand" => command(data),
        "SyncPlayGroupUpdate" => group_update(data),
        _ => None,
    }
}

fn command(data: &serde_json::Value) -> Option<SyncMessage> {
    let kind = match data["Command"].as_str()? {
        "Unpause" => SyncCommandKind::Play,
        "Pause" => SyncCommandKind::Pause,
        "Seek" => SyncCommandKind::Seek,
        "Stop" => SyncCommandKind::Stop,
        _ => return None,
    };
    let when_ms = parse_ms(data["When"].as_str()?)?;
    Some(SyncMessage::Command {
        kind,
        entry_id: data["PlaylistItemId"].as_str()?.to_string(),
        position_ticks: data["PositionTicks"].as_i64().unwrap_or(0).max(0),
        when_ms,
        emitted_ms: data["EmittedAt"]
            .as_str()
            .and_then(parse_ms)
            .unwrap_or(when_ms),
    })
}

fn group_update(update: &serde_json::Value) -> Option<SyncMessage> {
    let data = &update["Data"];
    let name = || data.as_str().unwrap_or_default().to_string();
    Some(match update["Type"].as_str()? {
        "GroupJoined" => SyncMessage::Joined {
            group: serde_json::from_value::<GroupInfo>(data.clone())
                .ok()?
                .into(),
        },
        "GroupLeft" | "NotInGroup" => SyncMessage::Left,
        "UserJoined" => SyncMessage::PersonJoined { name: name() },
        "UserLeft" => SyncMessage::PersonLeft { name: name() },
        "GroupDoesNotExist" => SyncMessage::Refused {
            reason: SyncRefusal::NoSuchGroup,
        },
        "LibraryAccessDenied" => SyncMessage::Refused {
            reason: SyncRefusal::NoAccess,
        },
        "StateUpdate" => SyncMessage::Waiting {
            is_waiting: data["State"].as_str()? == "Waiting",
        },
        "PlayQueue" => queue(data)?,
        _ => return None,
    })
}

fn queue(data: &serde_json::Value) -> Option<SyncMessage> {
    let items = data["Playlist"]
        .as_array()?
        .iter()
        .filter_map(|item| {
            Some(SyncQueueItem {
                item_id: item["ItemId"].as_str()?.to_string(),
                entry_id: item["PlaylistItemId"].as_str()?.to_string(),
            })
        })
        .collect();
    let reason = data["Reason"].as_str()?;
    Some(SyncMessage::Queue {
        items,
        index: i32::try_from(data["PlayingItemIndex"].as_i64()?).ok()?,
        start_ticks: data["StartPositionTicks"].as_i64().unwrap_or(0).max(0),
        is_new: matches!(
            reason,
            "NewPlaylist" | "SetCurrentItem" | "NextItem" | "PreviousItem"
        ),
        updated_ms: data["LastUpdate"].as_str().and_then(parse_ms).unwrap_or(0),
    })
}

/// What a player must do to be where the others are.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Enum)]
pub enum SyncCorrection {
    None,
    /// Play a little faster or slower for a moment: nobody notices.
    Speed {
        rate: f64,
    },
    /// Too far: jump.
    Jump {
        seconds: f64,
    },
}

/// `expected`: where the group is. `usual_rate`: speed chosen by the user (always 1 in a group).
#[uniffi::export]
pub fn sync_correction(position: f64, expected: f64, is_correcting: bool) -> SyncCorrection {
    // Before the start: a negative time would be counted from the end by the player.
    let expected = expected.max(0.0);
    let late = expected - position;
    if !late.is_finite() {
        return SyncCorrection::None;
    }
    // Once started, a correction goes on until the players are really together.
    let tolerance = if is_correcting { 0.03 } else { 0.12 };
    if late.abs() < tolerance {
        SyncCorrection::None
    } else if late.abs() > 2.5 {
        SyncCorrection::Jump { seconds: expected }
    } else {
        SyncCorrection::Speed {
            rate: 1.0 + (late / 2.0).clamp(-0.08, 0.08),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times_of_the_server_keep_their_milliseconds() {
        assert_eq!(parse_ms("1970-01-01T00:00:01.2345678Z"), Some(1234));
        assert_eq!(parse_ms("1970-01-01T00:00:01Z"), Some(1000));
        assert_eq!(parse_ms("1970-01-01T00:00:01.5Z"), Some(1500));
        assert_eq!(parse_ms("soon"), None);
        assert_eq!(iso8601_ms(1234), "1970-01-01T00:00:01.234Z");
        for ms in [0, 7, 1_798_675_201_999] {
            assert_eq!(parse_ms(&iso8601_ms(ms)), Some(ms));
        }
    }

    #[test]
    fn the_clock_is_read_in_the_middle_of_the_exchange() {
        // The server is 1000 ms ahead; 40 ms to go, 40 ms to come back, 5 ms of work.
        let sample = clock_from(0.0, 1040.0, 1045.0, 85.0).unwrap();
        assert_eq!((sample.offset_ms, sample.round_trip_ms), (1000.0, 80.0));
        let slow = ClockSample {
            offset_ms: 1300.0,
            round_trip_ms: 700.0,
        };
        assert_eq!(best_clock(vec![slow, sample]), Some(sample));
        assert_eq!(best_clock(vec![]), None);
        // The clock of the server was set again during the exchange: this would have looked like the best sample.
        assert_eq!(clock_from(0.0, 1040.0, 1245.0, 85.0), None);
        assert_eq!(clock_from(0.0, 1040.0, 940.0, 85.0), None);
    }

    fn read(kind: &str, data: &str) -> Option<SyncMessage> {
        parse_sync_message(format!(r#"{{"MessageType":"{kind}","Data":{data}}}"#))
    }

    #[test]
    fn messages_of_a_group() {
        let update = |kind: &str, data: &str| {
            read(
                "SyncPlayGroupUpdate",
                &format!(r#"{{"GroupId":"g","Type":"{kind}","Data":{data}}}"#),
            )
        };
        assert_eq!(
            update(
                "GroupJoined",
                r#"{"GroupId":"g","GroupName":"Movie night","State":"Idle","Participants":["Ana"]}"#
            ),
            Some(SyncMessage::Joined {
                group: SyncGroup {
                    id: "g".into(),
                    name: "Movie night".into(),
                    participants: vec!["Ana".into()]
                }
            })
        );
        assert_eq!(
            update("UserJoined", r#""Ben""#),
            Some(SyncMessage::PersonJoined { name: "Ben".into() })
        );
        assert_eq!(update("NotInGroup", r#""""#), Some(SyncMessage::Left));
        assert_eq!(
            update("StateUpdate", r#"{"State":"Waiting","Reason":"Buffer"}"#),
            Some(SyncMessage::Waiting { is_waiting: true })
        );
        let queue = update(
            "PlayQueue",
            r#"{"Reason":"NextItem","LastUpdate":"1970-01-01T00:00:01Z","PlayingItemIndex":1,"StartPositionTicks":5,
                "Playlist":[{"ItemId":"a","PlaylistItemId":"1"},{"ItemId":"a","PlaylistItemId":"2"}]}"#,
        );
        let Some(SyncMessage::Queue {
            items,
            index,
            start_ticks,
            is_new,
            updated_ms,
        }) = queue
        else {
            panic!("queue expected");
        };
        assert_eq!(items[1].entry_id, "2");
        assert_eq!((index, start_ticks, is_new, updated_ms), (1, 5, true, 1000));
        assert_eq!(update("Later", "null"), None, "a message of a newer server");
    }

    #[test]
    fn commands_and_other_messages() {
        let play = read(
            "SyncPlayCommand",
            r#"{"PlaylistItemId":"1","When":"1970-01-01T00:00:02.5Z","PositionTicks":10,"Command":"Unpause","EmittedAt":"1970-01-01T00:00:02Z"}"#,
        );
        assert_eq!(
            play,
            Some(SyncMessage::Command {
                kind: SyncCommandKind::Play,
                entry_id: "1".into(),
                position_ticks: 10,
                when_ms: 2500,
                emitted_ms: 2000
            })
        );
        assert_eq!(
            read("ForceKeepAlive", "60"),
            Some(SyncMessage::KeepAlive { seconds: 60 })
        );
        assert_eq!(read("LibraryChanged", "{}"), None);
        assert_eq!(parse_sync_message("not json".into()), None);
    }

    #[test]
    fn a_late_player_catches_up_without_being_noticed() {
        assert_eq!(sync_correction(10.0, 10.05, false), SyncCorrection::None);
        // Once started, until they are together.
        let SyncCorrection::Speed { rate } = sync_correction(10.0, 10.05, true) else {
            panic!("a small correction expected");
        };
        assert!((rate - 1.025).abs() < 0.001);
        assert_eq!(
            sync_correction(10.0, 11.0, false),
            SyncCorrection::Speed { rate: 1.08 }
        );
        assert_eq!(
            sync_correction(10.0, 9.0, false),
            SyncCorrection::Speed { rate: 0.92 }
        );
        assert_eq!(
            sync_correction(10.0, 60.0, false),
            SyncCorrection::Jump { seconds: 60.0 }
        );
        assert_eq!(sync_correction(f64::NAN, 9.0, false), SyncCorrection::None);
        // Before the start: the player would count a negative time from the end.
        assert_eq!(sync_correction(0.0, -9.0, false), SyncCorrection::None);
        assert_eq!(
            sync_correction(8.0, -9.0, false),
            SyncCorrection::Jump { seconds: 0.0 }
        );
    }
}
