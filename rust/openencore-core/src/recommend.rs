//! On-device recommendations from listening history and likes.

use rusqlite::{params, Connection};
use std::collections::{HashMap, HashSet};

use crate::{
    db::tracks_where,
    library::albums_where,
    models::*,
    util::{hash_str, normalize, Rng},
};

const DAY: i64 = 86_400_000;

/// A play counts from 30 seconds, or when a short track finishes.
pub fn record_play(c: &Connection, id: &str, listened_ms: u64, completed: bool, now: i64) -> Result<bool> {
    if listened_ms < 30_000 && !completed {
        return Ok(false);
    }
    c.execute(
        "INSERT INTO history (track_id, played_at, listened_ms, completed) SELECT id, ?2, ?3, ?4 FROM tracks WHERE id = ?1",
        params![id, now, listened_ms as i64, completed],
    )?;
    c.execute("UPDATE tracks SET play_count = play_count + 1, last_played = ?2 WHERE id = ?1", params![id, now])?;
    Ok(true)
}

pub fn recently_played(c: &Connection, limit: u32) -> Result<Vec<Track>> {
    tracks_where(c, "WHERE t.last_played IS NOT NULL ORDER BY t.last_played DESC LIMIT ?1", [limit])
}

pub fn favorite_albums(c: &Connection, limit: u32) -> Result<Vec<Album>> {
    albums_where(c, "WHERE saved = 1 OR plays > 0 ORDER BY saved DESC, plays DESC, added DESC LIMIT ?1", [limit])
}

struct Taste {
    artists: HashMap<String, f64>,
    genres: HashMap<String, f64>,
}

/// Recent plays weigh most (half-life of 30 days); a like is worth four plays.
fn taste(c: &Connection, now: i64) -> Result<Taste> {
    let mut t = Taste { artists: HashMap::new(), genres: HashMap::new() };
    let mut add = |artist: String, genre: String, w: f64| {
        if !artist.is_empty() {
            *t.artists.entry(artist).or_default() += w;
        }
        if !genre.is_empty() {
            *t.genres.entry(normalize(&genre)).or_default() += w;
        }
    };
    let mut st = c.prepare_cached(
        "SELECT t.artist_id, t.genre, h.played_at, h.completed FROM history h JOIN tracks t ON t.id = h.track_id
         ORDER BY h.played_at DESC LIMIT 2000",
    )?;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let age = (now - r.get::<_, i64>(2)?).max(0) as f64 / DAY as f64;
        let w = 0.5f64.powf(age / 30.0) * if r.get::<_, bool>(3)? { 1.0 } else { 0.5 };
        add(r.get(0)?, r.get(1)?, w);
    }
    let mut st = c.prepare_cached("SELECT artist_id, genre FROM tracks WHERE liked_at IS NOT NULL")?;
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        add(r.get(0)?, r.get(1)?, 4.0);
    }
    Ok(t)
}

fn library(c: &Connection) -> Result<Vec<(Track, Option<i64>)>> {
    let last: HashMap<String, i64> = {
        let mut st = c.prepare_cached("SELECT id, last_played FROM tracks WHERE last_played IS NOT NULL")?;
        let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        rows.collect::<rusqlite::Result<_>>()?
    };
    let tracks = tracks_where(c, "ORDER BY t.id", [])?;
    Ok(tracks.into_iter().map(|t| { let l = last.get(&t.id).copied(); (t, l) }).collect())
}

/// At most `per` tracks by one artist, so a mix has variety.
fn spread(tracks: Vec<Track>, per: usize, limit: usize) -> Vec<Track> {
    let mut seen: HashMap<String, usize> = HashMap::new();
    let (mut out, mut rest) = (vec![], vec![]);
    for t in tracks {
        let n = seen.entry(t.artist_id.clone()).or_default();
        *n += 1;
        if *n <= per { out.push(t) } else { rest.push(t) }
    }
    out.extend(rest);
    out.truncate(limit);
    out
}

/// Tracks that fit your taste and that you haven't just heard.
pub fn recommendations(c: &Connection, now: i64, limit: u32) -> Result<Vec<Track>> {
    let taste = taste(c, now)?;
    let mut rng = Rng::new((now / DAY) as u64);
    let mut scored: Vec<(f64, Track)> = library(c)?
        .into_iter()
        .filter(|(_, last)| last.is_none_or(|l| now - l > 2 * DAY))
        .map(|(t, last)| {
            let artist = taste.artists.get(&t.artist_id).copied().unwrap_or(0.0);
            let genre = taste.genres.get(&normalize(&t.genre)).copied().unwrap_or(0.0);
            let novelty = if last.is_none() { 1.0 } else { 0.0 };
            // The jitter changes daily, so the shelf does too.
            let jitter = rng.below(1000) as f64 / 1000.0;
            ((1.0 + artist).ln() * 1.5 + (1.0 + genre).ln() + novelty + jitter, t)
        })
        .collect();
    scored.sort_by(|a, b| b.0.total_cmp(&a.0));
    Ok(spread(scored.into_iter().map(|(_, t)| t).collect(), 2, limit as usize))
}

pub fn daily_mixes(c: &Connection, now: i64) -> Result<Vec<Mix>> {
    const SIZE: usize = 30;
    const MIN: usize = 4;
    let day = now / DAY;
    let lib = library(c)?;
    let taste = taste(c, now)?;
    let mut mixes = vec![];
    let mut push = |key: &str, title: String, subtitle: &str, mut tracks: Vec<Track>| {
        if tracks.len() < MIN {
            return;
        }
        let seed = u64::from_str_radix(&hash_str(key)[..12], 16).unwrap_or(0) ^ day as u64;
        Rng::new(seed).shuffle(&mut tracks);
        mixes.push(Mix { id: format!("mix:{key}"), title, subtitle: subtitle.into(), tracks: spread(tracks, 4, SIZE) });
    };

    let mut by_genre: HashMap<String, Vec<Track>> = HashMap::new();
    for (t, _) in lib.iter().filter(|(t, _)| !t.genre.is_empty()) {
        by_genre.entry(normalize(&t.genre)).or_default().push(t.clone());
    }
    let mut genres: Vec<_> = by_genre.into_iter().collect();
    genres.sort_by(|a, b| {
        let w = |g: &str| taste.genres.get(g).copied().unwrap_or(0.0);
        w(&b.0).total_cmp(&w(&a.0)).then(b.1.len().cmp(&a.1.len())).then(a.0.cmp(&b.0))
    });
    for (key, tracks) in genres.into_iter().filter(|(_, t)| t.len() >= MIN).take(4) {
        let name = tracks[0].genre.clone();
        push(&format!("genre-{key}"), format!("{name} Mix"), "Refreshed every day", tracks);
    }
    let pick = |f: &dyn Fn(&Track, Option<i64>) -> bool| -> Vec<Track> {
        lib.iter().filter(|(t, l)| f(t, *l)).map(|(t, _)| t.clone()).collect()
    };
    push("heavy", "Heavy Rotation".into(), "What you keep coming back to", pick(&|t, _| t.play_count >= 3));
    push(
        "rediscover",
        "Rediscover".into(),
        "Favorites you haven't heard lately",
        pick(&|t, l| (t.liked || t.play_count >= 2) && l.is_none_or(|l| now - l > 21 * DAY)),
    );
    push("unplayed", "First Listen".into(), "In your library, never played", pick(&|t, l| l.is_none() && t.play_count == 0));
    Ok(mixes)
}

/// A mix that starts with one track and drifts through similar ones.
pub fn mix_from(c: &Connection, id: &str, now: i64, limit: u32) -> Result<Vec<Track>> {
    let seed = crate::db::track(c, id)?;
    let taste = taste(c, now)?;
    let mut rng = Rng::new(now as u64);
    let mut scored: Vec<(f64, Track)> = library(c)?
        .into_iter()
        .filter(|(t, _)| t.id != seed.id)
        .map(|(t, _)| {
            let mut s = rng.below(1000) as f64 / 1000.0;
            if t.artist_id == seed.artist_id { s += 2.0 }
            if !seed.genre.is_empty() && normalize(&t.genre) == normalize(&seed.genre) { s += 2.5 }
            if let (Some(a), Some(b)) = (t.year, seed.year) {
                if a.abs_diff(b) <= 5 { s += 0.5 }
            }
            s += (1.0 + taste.artists.get(&t.artist_id).copied().unwrap_or(0.0)).ln() * 0.3;
            (s, t)
        })
        .filter(|(s, _)| *s >= 1.0)
        .collect();
    scored.sort_by(|a, b| b.0.total_cmp(&a.0));
    let mut out = vec![seed];
    out.extend(spread(scored.into_iter().map(|(_, t)| t).collect(), 3, limit.saturating_sub(1) as usize));
    let mut ids = HashSet::new();
    out.retain(|t| ids.insert(t.id.clone()));
    Ok(out)
}
