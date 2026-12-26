//! Instant local search: prefix full-text match, then typo-tolerant fallback.

use rusqlite::{params, Connection};

use crate::{
    db::tracks_where,
    library::{albums_where, artists_where, playlists_where},
    models::*,
    util::{normalize, within_distance},
};

/// Every query word must begin a word of `text`; `fuzzy` allows small typos.
fn matches(text: &str, words: &[&str], fuzzy: bool) -> bool {
    let text = normalize(text);
    words.iter().all(|w| {
        text.split(' ').any(|t| {
            t.starts_with(w) || (fuzzy && w.chars().count() >= 4 && {
                let n = w.chars().count();
                let max = if n >= 8 { 2 } else { 1 };
                let head: String = t.chars().take(n).collect();
                within_distance(&head, w, max) || within_distance(t, w, max)
            })
        })
    })
}

pub fn search(c: &Connection, query: &str, limit: u32) -> Result<SearchResults> {
    let q = normalize(query);
    let words: Vec<&str> = q.split(' ').filter(|w| !w.is_empty()).collect();
    if words.is_empty() {
        return Ok(SearchResults::default());
    }
    let limit = limit as usize;
    let fts = words.iter().map(|w| format!("\"{w}\"*")).collect::<Vec<_>>().join(" ");
    // Title hits outrank artist, album and genre hits; plays and likes break ties.
    let mut tracks = tracks_where(
        c,
        "JOIN (SELECT id AS fid, bm25(tracks_fts, 0, 10, 6, 3, 1) AS score FROM tracks_fts WHERE tracks_fts MATCH ?1) f
         ON f.fid = t.id
         ORDER BY f.score - MIN(t.play_count, 20) * 0.05 - (t.liked_at IS NOT NULL) * 0.5 LIMIT ?2",
        params![fts, limit as i64],
    )?;
    let fuzzy = tracks.is_empty();
    if fuzzy {
        tracks = tracks_where(c, "ORDER BY t.play_count DESC", [])?
            .into_iter()
            .filter(|t| matches(&format!("{} {} {}", t.title, t.artist, t.album), &words, true))
            .take(limit)
            .collect();
    }
    let mut albums = albums_where(c, "ORDER BY plays DESC, title COLLATE NOCASE", [])?;
    albums.retain(|a| matches(&format!("{} {}", a.title, a.artist), &words, fuzzy));
    let mut artists = artists_where(c, "ORDER BY n DESC", [])?;
    artists.retain(|a| matches(&a.name, &words, fuzzy));
    let mut playlists = playlists_where(c, "", [])?;
    playlists.retain(|p| matches(&p.name, &words, true));
    albums.truncate(limit);
    artists.truncate(limit);
    playlists.truncate(limit);
    Ok(SearchResults { tracks, albums, artists, playlists })
}

pub fn add_recent(c: &Connection, query: &str, now: i64) -> Result<()> {
    let q = query.trim();
    if q.is_empty() {
        return Ok(());
    }
    c.execute("DELETE FROM recent_searches WHERE query = ?1 COLLATE NOCASE", [q])?;
    c.execute("INSERT INTO recent_searches (query, at) VALUES (?1, ?2)", params![q, now])?;
    c.execute("DELETE FROM recent_searches WHERE query NOT IN (SELECT query FROM recent_searches ORDER BY at DESC, rowid DESC LIMIT 12)", [])?;
    Ok(())
}

pub fn recent(c: &Connection) -> Result<Vec<String>> {
    let mut st = c.prepare_cached("SELECT query FROM recent_searches ORDER BY at DESC, rowid DESC")?;
    let rows = st.query_map([], |r| r.get(0))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}
