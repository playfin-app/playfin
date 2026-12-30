//! Resume rules, the same everywhere: where a playback resumes, and from when an item counts as finished.
//! They follow Jellyfin's default rules, which are not the same for a movie and for an audiobook.

const TICKS_PER_MINUTE: i64 = 600_000_000;

fn is_audiobook(item_type: Option<&str>) -> bool {
    item_type.is_some_and(|t| t.eq_ignore_ascii_case("AudioBook"))
}

/// Is an item stopped at this position finished?
/// Movie, episode: beyond 90%. Audiobook: less than 5 minutes left (10% of a book of 10 hours is a whole hour), or
/// less than 10% for a short part.
#[uniffi::export]
pub fn is_finished(
    position_ticks: i64,
    run_time_ticks: Option<i64>,
    item_type: Option<String>,
) -> bool {
    let Some(total) = run_time_ticks.filter(|total| *total > 0) else {
        return false;
    };
    let mut credits = total / 10;
    if is_audiobook(item_type.as_deref()) {
        credits = credits.min(5 * TICKS_PER_MINUTE);
    }
    position_ticks >= total - credits
}

/// Position to resume at (0: from the start). A movie stopped in its first 5% starts again; an audiobook resumes
/// where it was stopped, however early.
#[uniffi::export]
pub fn resume_position_ticks(
    position_ticks: i64,
    run_time_ticks: Option<i64>,
    item_type: Option<String>,
) -> i64 {
    let barely_started = !is_audiobook(item_type.as_deref())
        && run_time_ticks.is_some_and(|total| position_ticks < total / 20);
    if position_ticks <= 0
        || barely_started
        || is_finished(position_ticks, run_time_ticks, item_type)
    {
        0
    } else {
        position_ticks
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 60 * TICKS_PER_MINUTE;

    fn resume(position: i64, total: i64, kind: &str) -> i64 {
        resume_position_ticks(position, Some(total), Some(kind.into()))
    }

    #[test]
    fn a_movie_resumes_between_5_and_90_percent() {
        assert_eq!(resume(HOUR / 40, HOUR, "Movie"), 0);
        assert_eq!(resume(HOUR / 2, HOUR, "Movie"), HOUR / 2);
        assert_eq!(resume(HOUR * 95 / 100, HOUR, "Movie"), 0);
        assert_eq!(
            resume_position_ticks(TICKS_PER_MINUTE, None, None),
            TICKS_PER_MINUTE,
            "unknown duration: position kept"
        );
    }

    #[test]
    fn an_audiobook_resumes_where_it_was_stopped() {
        let early = 25 * TICKS_PER_MINUTE;
        let late = 9 * HOUR + 15 * TICKS_PER_MINUTE;
        assert_eq!(resume(early, 10 * HOUR, "AudioBook"), early);
        assert_eq!(resume(late, 10 * HOUR, "AudioBook"), late);
        assert_eq!(
            resume(10 * HOUR - 4 * TICKS_PER_MINUTE, 10 * HOUR, "AudioBook"),
            0,
            "less than 5 minutes left: finished"
        );
        // A part of 4 minutes is not finished in its middle.
        let part = 4 * TICKS_PER_MINUTE;
        assert_eq!(resume(part / 2, part, "AudioBook"), part / 2);
        assert!(is_finished(part, Some(part), Some("AudioBook".into())));
    }
}
