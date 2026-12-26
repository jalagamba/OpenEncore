//! SQLite schema, migrations and row mapping.

use rusqlite::{params, Connection, OptionalExtension, Row};
use std::path::Path;

use crate::{
    models::{CoreError, Result, Track},
    util::normalize,
};

/// Raise this when the tables change, and add the upgrade step to `open`.
const VERSION: i64 = 2;

const SCHEMA: &str = r#"
CREATE TABLE tracks (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL, artist TEXT NOT NULL, artist_id TEXT NOT NULL DEFAULT '',
    album TEXT NOT NULL DEFAULT '', album_id TEXT NOT NULL DEFAULT '', album_artist TEXT NOT NULL DEFAULT '',
    genre TEXT NOT NULL DEFAULT '', year INTEGER, track_no INTEGER, disc_no INTEGER,
    duration_ms INTEGER NOT NULL DEFAULT 0, artwork TEXT, file_path TEXT, file_size INTEGER NOT NULL DEFAULT 0,
    content_hash TEXT, format TEXT NOT NULL DEFAULT '', bitrate_kbps INTEGER, sample_rate INTEGER,
    liked_at INTEGER, play_count INTEGER NOT NULL DEFAULT 0, last_played INTEGER, added_at INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX tracks_album ON tracks(album_id);
CREATE INDEX tracks_artist ON tracks(artist_id);
CREATE INDEX tracks_hash ON tracks(content_hash);
CREATE VIRTUAL TABLE tracks_fts USING fts5(id UNINDEXED, title, artist, album, genre, tokenize='unicode61 remove_diacritics 2', prefix='2 3');

CREATE TABLE liked_albums (id TEXT PRIMARY KEY, saved_at INTEGER NOT NULL);
CREATE TABLE liked_artists (id TEXT PRIMARY KEY, saved_at INTEGER NOT NULL);
CREATE TABLE playlists (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
);
CREATE TABLE playlist_items (
    playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    position INTEGER NOT NULL, PRIMARY KEY (playlist_id, track_id)
);
CREATE TABLE collections (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL);
CREATE TABLE collection_items (
    collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    kind TEXT NOT NULL, ref_id TEXT NOT NULL, position INTEGER NOT NULL,
    PRIMARY KEY (collection_id, kind, ref_id)
);
CREATE TABLE history (
    id INTEGER PRIMARY KEY, track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    played_at INTEGER NOT NULL, listened_ms INTEGER NOT NULL, completed INTEGER NOT NULL
);
CREATE INDEX history_time ON history(played_at);
CREATE TABLE recent_searches (query TEXT PRIMARY KEY, at INTEGER NOT NULL);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
"#;

pub fn open(path: &Path) -> Result<Connection> {
    let mut conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=4000;")?;
    match conn.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? {
        0 => {
            let tx = conn.transaction()?;
            tx.execute_batch(SCHEMA)?;
            tx.execute_batch(&format!("PRAGMA user_version={VERSION}"))?;
            tx.commit()?;
        }
        VERSION => {}
        _ => return Err(CoreError::Database("This library was made by a different version of the app".into())),
    }
    Ok(conn)
}

/// Column list for `track_from_row`; the table must be aliased `t`.
pub const TRACK: &str = "t.id, t.title, t.artist, t.artist_id, t.album, t.album_id, t.album_artist, t.genre, \
    t.year, t.track_no, t.disc_no, t.duration_ms, t.artwork, t.file_path, t.format, t.bitrate_kbps, t.sample_rate, \
    t.liked_at IS NOT NULL, t.play_count, t.added_at";

pub fn track_from_row(r: &Row) -> rusqlite::Result<Track> {
    Ok(Track {
        id: r.get(0)?,
        title: r.get(1)?,
        artist: r.get(2)?,
        artist_id: r.get(3)?,
        album: r.get(4)?,
        album_id: r.get(5)?,
        album_artist: r.get(6)?,
        genre: r.get(7)?,
        year: r.get(8)?,
        track_no: r.get(9)?,
        disc_no: r.get(10)?,
        duration_ms: r.get::<_, i64>(11)?.max(0) as u64,
        artwork: r.get(12)?,
        file_path: r.get(13)?,
        format: r.get(14)?,
        bitrate_kbps: r.get(15)?,
        sample_rate: r.get(16)?,
        liked: r.get(17)?,
        play_count: r.get(18)?,
        added_at: r.get(19)?,
    })
}

pub fn tracks_where(c: &Connection, tail: &str, args: impl rusqlite::Params) -> Result<Vec<Track>> {
    let mut st = c.prepare_cached(&format!("SELECT {TRACK} FROM tracks t {tail}"))?;
    let rows = st.query_map(args, track_from_row)?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn track(c: &Connection, id: &str) -> Result<Track> {
    tracks_where(c, "WHERE t.id = ?1", [id])?.pop().ok_or_else(|| CoreError::NotFound(id.into()))
}

/// Adds an imported track. When its file had gone missing, the row (with its
/// edits, likes and play count) stays and only points at the new copy.
pub fn insert(c: &Connection, t: &Track, size: u64, hash: &str, now: i64) -> Result<()> {
    c.prepare_cached(
        "INSERT INTO tracks (id, title, artist, artist_id, album, album_id, album_artist, genre, year, track_no, disc_no,
            duration_ms, artwork, file_path, file_size, content_hash, format, bitrate_kbps, sample_rate, added_at)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20)
         ON CONFLICT(id) DO UPDATE SET file_path = excluded.file_path, file_size = excluded.file_size,
            artwork = COALESCE(artwork, excluded.artwork)",
    )?
    .execute(params![
        t.id, t.title, t.artist, t.artist_id, t.album, t.album_id, t.album_artist, t.genre, t.year, t.track_no, t.disc_no,
        t.duration_ms as i64, t.artwork, t.file_path, size as i64, hash, t.format, t.bitrate_kbps, t.sample_rate, now,
    ])?;
    index(c, &t.id)
}

/// Rebuilds one track's search entry from its row.
pub fn index(c: &Connection, id: &str) -> Result<()> {
    c.prepare_cached("DELETE FROM tracks_fts WHERE id = ?1")?.execute([id])?;
    if let Some(t) = track(c, id).map(Some).or_else(|e| if matches!(e, CoreError::NotFound(_)) { Ok(None) } else { Err(e) })? {
        c.prepare_cached("INSERT INTO tracks_fts (id, title, artist, album, genre) VALUES (?1,?2,?3,?4,?5)")?.execute(
            params![t.id, normalize(&t.title), normalize(&t.artist), normalize(&t.album), normalize(&t.genre)],
        )?;
    }
    Ok(())
}

pub fn get_setting(c: &Connection, key: &str) -> Result<Option<String>> {
    Ok(c.query_row("SELECT value FROM settings WHERE key = ?1", [key], |r| r.get(0)).optional()?)
}

pub fn set_setting(c: &Connection, key: &str, value: &str) -> Result<()> {
    c.prepare_cached("INSERT INTO settings (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value")?
        .execute([key, value])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reopens_its_own_library_and_refuses_an_unknown_one() {
        let path = std::env::temp_dir().join(format!("openencore-schema-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&path);
        set_setting(&open(&path).unwrap(), "crossfade", "4").unwrap();
        let c = open(&path).unwrap();
        assert_eq!(get_setting(&c, "crossfade").unwrap().as_deref(), Some("4"));
        c.execute_batch("PRAGMA user_version = 99").unwrap();
        drop(c);
        assert!(matches!(open(&path), Err(CoreError::Database(_))));
        let _ = std::fs::remove_file(&path);
    }
}
