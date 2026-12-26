//! Importing, browsing, editing, playlists and collections.

use rusqlite::{params, Connection};
use std::{
    collections::HashMap,
    fs,
    path::{Path, PathBuf},
};

use crate::{
    db::{self, tracks_where},
    metadata,
    models::*,
    util::{hash_bytes, hash_file, hash_str, normalize},
};

fn local_artist_id(name: &str) -> String {
    format!("local-artist:{}", hash_str(&normalize(name)))
}

fn local_album_id(album: &str, album_artist: &str) -> String {
    if album.trim().is_empty() {
        return String::new();
    }
    format!("local-album:{}", hash_str(&format!("{}\u{1}{}", normalize(album_artist), normalize(album))))
}

fn image_ext(b: &[u8]) -> &'static str {
    match b {
        [0x89, b'P', b'N', b'G', ..] => "png",
        [b'G', b'I', b'F', ..] => "gif",
        [b'R', b'I', b'F', b'F', ..] => "webp",
        _ => "jpg",
    }
}

/// Stores artwork by content, so an album's tracks share one image.
pub fn store_artwork(root: &Path, data: &[u8]) -> Result<String> {
    let rel = format!("Artwork/{}.{}", hash_bytes(data), image_ext(data));
    let path = root.join(&rel);
    if !path.exists() {
        fs::write(path, data)?;
    }
    Ok(rel)
}

/// Moves a file, copying when it crosses volumes.
pub fn move_file(from: &Path, to: &Path) -> Result<()> {
    if let Some(dir) = to.parent() {
        fs::create_dir_all(dir)?;
    }
    if fs::rename(from, to).is_err() {
        fs::copy(from, to)?;
        fs::remove_file(from)?;
    }
    Ok(())
}

/// Takes ownership of `staged` (a private copy), and adds it to the library.
pub fn import_file(c: &mut Connection, root: &Path, staged: &Path, name: &str, now: i64) -> Result<ImportResult> {
    let hash = hash_file(staged)?;
    let existing = tracks_where(c, "WHERE t.content_hash = ?1", [&hash])?
        .into_iter()
        .find(|t| root.join(&t.file_path).exists());
    if let Some(track) = existing {
        let _ = fs::remove_file(staged);
        return Ok(ImportResult { track, duplicate: true });
    }
    let p = metadata::read(staged, name)?;
    let ext = Path::new(name).extension().and_then(|e| e.to_str()).unwrap_or("mp3").to_lowercase();
    let rel = format!("Media/Imported/{hash}.{ext}");
    let size = fs::metadata(staged)?.len();
    let artwork = p.artwork.as_deref().map(|d| store_artwork(root, d)).transpose()?;
    let album_artist = if p.album_artist.is_empty() { p.artist.clone() } else { p.album_artist.clone() };
    let id = format!("local:{hash}");
    let track = Track {
        id: id.clone(),
        artist_id: local_artist_id(&p.artist),
        album_id: local_album_id(&p.album, &album_artist),
        title: p.title,
        artist: p.artist,
        album: p.album,
        album_artist,
        genre: p.genre,
        year: p.year,
        track_no: p.track_no,
        disc_no: p.disc_no,
        duration_ms: p.duration_ms,
        artwork,
        file_path: rel.clone(),
        format: p.format,
        bitrate_kbps: p.bitrate_kbps,
        sample_rate: p.sample_rate,
        ..Default::default()
    };
    move_file(staged, &root.join(&rel))?;
    let tx = c.transaction()?;
    db::insert(&tx, &track, size, &hash, now)?;
    tx.commit()?;
    Ok(ImportResult { track: db::track(c, &id)?, duplicate: false })
}

pub fn tracks(c: &Connection, scope: &LibraryScope, sort: TrackSort) -> Result<Vec<Track>> {
    let (cond, arg, natural): (String, String, &str) = match scope {
        LibraryScope::All => ("WHERE ?1 = ''".into(), String::new(), "t.added_at DESC, t.rowid DESC"),
        LibraryScope::Liked => ("WHERE t.liked_at IS NOT NULL AND ?1 = ''".into(), String::new(), "t.liked_at DESC"),
        LibraryScope::Album { id } => (
            "WHERE t.album_id = ?1".into(),
            id.clone(),
            "COALESCE(t.disc_no, 1), COALESCE(t.track_no, 9999), t.title COLLATE NOCASE",
        ),
        LibraryScope::Artist { id } => (
            "WHERE t.artist_id = ?1".into(),
            id.clone(),
            "t.year DESC, t.album COLLATE NOCASE, COALESCE(t.disc_no, 1), t.track_no",
        ),
        LibraryScope::Playlist { id } => {
            ("JOIN playlist_items p ON p.track_id = t.id WHERE p.playlist_id = ?1".into(), id.clone(), "p.position")
        }
        LibraryScope::Genre { name } => {
            ("WHERE t.genre = ?1 COLLATE NOCASE".into(), name.clone(), "t.play_count DESC, t.title COLLATE NOCASE")
        }
    };
    let order = match sort {
        TrackSort::Natural => natural,
        TrackSort::Title => "t.title COLLATE NOCASE",
        TrackSort::Artist => "t.artist COLLATE NOCASE, t.album COLLATE NOCASE, t.disc_no, t.track_no",
        TrackSort::RecentlyAdded => "t.added_at DESC, t.rowid DESC",
        TrackSort::MostPlayed => "t.play_count DESC, t.last_played DESC",
    };
    tracks_where(c, &format!("{cond} ORDER BY {order}"), [arg])
}

pub fn tracks_by_ids(c: &Connection, ids: &[String]) -> Result<HashMap<String, Track>> {
    let mut out = HashMap::with_capacity(ids.len());
    for chunk in ids.chunks(400) {
        let marks = vec!["?"; chunk.len()].join(",");
        for t in tracks_where(c, &format!("WHERE t.id IN ({marks})"), rusqlite::params_from_iter(chunk))? {
            out.insert(t.id.clone(), t);
        }
    }
    Ok(out)
}

const ALBUMS: &str = "
    SELECT t.album_id AS id, MAX(t.album) AS title, MAX(CASE WHEN t.album_artist = '' THEN t.artist ELSE t.album_artist END) AS artist,
        MAX(t.artist_id) AS artist_id, MAX(t.artwork) AS artwork, MAX(t.year) AS year, COUNT(*) AS n,
        EXISTS (SELECT 1 FROM liked_albums s WHERE s.id = t.album_id) AS saved, SUM(t.play_count) AS plays, MAX(t.added_at) AS added
    FROM tracks t WHERE t.album_id != '' GROUP BY t.album_id";

/// `tail` is trusted SQL over columns id, title, artist, artist_id, saved, plays, added.
pub fn albums_where(c: &Connection, tail: &str, args: impl rusqlite::Params) -> Result<Vec<Album>> {
    let mut st = c.prepare_cached(&format!("WITH a AS ({ALBUMS}) SELECT * FROM a {tail}"))?;
    let rows = st.query_map(args, |r| {
        Ok(Album {
            id: r.get(0)?,
            title: r.get(1)?,
            artist: r.get(2)?,
            artist_id: r.get(3)?,
            artwork: r.get(4)?,
            year: r.get(5)?,
            track_count: r.get(6)?,
            saved: r.get(7)?,
        })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn artists_where(c: &Connection, tail: &str, args: impl rusqlite::Params) -> Result<Vec<Artist>> {
    let mut st = c.prepare_cached(&format!(
        "WITH a AS (
            SELECT t.artist_id AS id, MAX(t.artist) AS name, MAX(t.artwork) AS artwork, COUNT(*) AS n,
                EXISTS (SELECT 1 FROM liked_artists s WHERE s.id = t.artist_id) AS saved
            FROM tracks t WHERE t.artist_id != '' GROUP BY t.artist_id
        ) SELECT * FROM a {tail}"
    ))?;
    let rows = st.query_map(args, |r| {
        Ok(Artist { id: r.get(0)?, name: r.get(1)?, artwork: r.get(2)?, track_count: r.get(3)?, saved: r.get(4)? })
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

pub fn genres(c: &Connection) -> Result<Vec<Genre>> {
    let mut st = c.prepare_cached(
        "SELECT MAX(t.genre), COUNT(*), MAX(t.artwork) FROM tracks t WHERE t.genre != ''
         GROUP BY t.genre COLLATE NOCASE ORDER BY COUNT(*) DESC",
    )?;
    let rows = st.query_map([], |r| Ok(Genre { name: r.get(0)?, track_count: r.get(1)?, artwork: r.get(2)? }))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

// MARK: Playlists

pub fn playlists_where(c: &Connection, tail: &str, args: impl rusqlite::Params) -> Result<Vec<Playlist>> {
    let mut st = c.prepare_cached(&format!(
        "SELECT p.id, p.name, p.updated_at, COUNT(t.id), COALESCE(SUM(t.duration_ms), 0)
         FROM playlists p LEFT JOIN playlist_items i ON i.playlist_id = p.id LEFT JOIN tracks t ON t.id = i.track_id
         {tail} GROUP BY p.id ORDER BY p.updated_at DESC, p.rowid DESC"
    ))?;
    let mut out: Vec<Playlist> = st
        .query_map(args, |r| {
            Ok(Playlist {
                id: r.get(0)?,
                name: r.get(1)?,
                updated_at: r.get(2)?,
                track_count: r.get(3)?,
                duration_ms: r.get::<_, i64>(4)? as u64,
                artworks: vec![],
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    let mut art = c.prepare_cached(
        "SELECT t.artwork FROM playlist_items i JOIN tracks t ON t.id = i.track_id
         WHERE i.playlist_id = ?1 AND t.artwork IS NOT NULL GROUP BY t.artwork ORDER BY MIN(i.position) LIMIT 4",
    )?;
    for p in &mut out {
        p.artworks = art.query_map([&p.id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
    }
    Ok(out)
}

fn new_id(c: &Connection, prefix: &str) -> Result<String> {
    Ok(c.query_row("SELECT lower(hex(randomblob(10)))", [], |r| r.get::<_, String>(0)).map(|h| format!("{prefix}:{h}"))?)
}

fn required(name: &str) -> Result<&str> {
    let n = name.trim();
    if n.is_empty() { Err(CoreError::Invalid("Enter a name".into())) } else { Ok(n) }
}

pub fn create_playlist(c: &Connection, name: &str, now: i64) -> Result<String> {
    let id = new_id(c, "playlist")?;
    c.execute("INSERT INTO playlists (id, name, created_at, updated_at) VALUES (?1, ?2, ?3, ?3)", params![id, required(name)?, now])?;
    Ok(id)
}

pub fn rename_playlist(c: &Connection, id: &str, name: &str, now: i64) -> Result<()> {
    c.execute("UPDATE playlists SET name = ?2, updated_at = ?3 WHERE id = ?1", params![id, required(name)?, now])?;
    Ok(())
}

/// Returns how many were new to the playlist.
pub fn add_to_playlist(c: &mut Connection, id: &str, tracks: &[String], now: i64) -> Result<u32> {
    let tx = c.transaction()?;
    let mut pos: i64 =
        tx.query_row("SELECT COALESCE(MAX(position), -1) FROM playlist_items WHERE playlist_id = ?1", [id], |r| r.get(0))?;
    let mut added = 0;
    for t in tracks {
        pos += 1;
        added += tx.execute(
            "INSERT OR IGNORE INTO playlist_items (playlist_id, track_id, position) VALUES (?1, ?2, ?3)",
            params![id, t, pos],
        )? as u32;
    }
    tx.execute("UPDATE playlists SET updated_at = ?2 WHERE id = ?1", params![id, now])?;
    tx.commit()?;
    Ok(added)
}

/// Replaces the playlist's order (and membership) with `tracks`.
pub fn set_playlist_tracks(c: &mut Connection, id: &str, tracks: &[String], now: i64) -> Result<()> {
    let tx = c.transaction()?;
    tx.execute("DELETE FROM playlist_items WHERE playlist_id = ?1", [id])?;
    for (i, t) in tracks.iter().enumerate() {
        tx.execute(
            "INSERT OR IGNORE INTO playlist_items (playlist_id, track_id, position) VALUES (?1, ?2, ?3)",
            params![id, t, i as i64],
        )?;
    }
    tx.execute("UPDATE playlists SET updated_at = ?2 WHERE id = ?1", params![id, now])?;
    Ok(tx.commit()?)
}

/// Reads the entries of an M3U, M3U8 or PLS file.
pub fn parse_playlist(text: &str) -> Vec<String> {
    let text = text.trim_start_matches('\u{feff}');
    let pls = text.trim_start().to_lowercase().starts_with("[playlist]");
    text.lines()
        .map(str::trim)
        .filter_map(|l| {
            if pls {
                let (k, v) = l.split_once('=')?;
                k.trim().to_lowercase().starts_with("file").then(|| v.trim().to_string())
            } else {
                (!l.is_empty() && !l.starts_with('#')).then(|| l.to_string())
            }
        })
        .collect()
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let (mut out, mut i) = (Vec::with_capacity(b.len()), 0);
    while i < b.len() {
        let code = (b[i] == b'%').then(|| s.get(i + 1..i + 3)).flatten().and_then(|h| u8::from_str_radix(h, 16).ok());
        match code {
            Some(v) => {
                out.push(v);
                i += 3
            }
            None => {
                out.push(b[i]);
                i += 1
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Matches entries to files by the longest shared path ending, so absolute
/// paths from another computer still resolve.
pub fn import_playlist(c: &mut Connection, name: &str, text: &str, files: &[ImportedFile], now: i64) -> Result<PlaylistImportResult> {
    let parts = |p: &str| -> Vec<String> {
        p.replace('\\', "/").split('/').filter(|s| !s.is_empty() && *s != ".").rev().map(|s| s.to_lowercase()).collect()
    };
    let mut by_name: HashMap<String, Vec<(Vec<String>, &str)>> = HashMap::new();
    for f in files {
        let p = parts(&f.original_path);
        if let Some(n) = p.first().cloned() {
            by_name.entry(n).or_default().push((p, &f.track_id));
        }
    }
    let (mut ids, mut missing) = (vec![], vec![]);
    for entry in parse_playlist(text) {
        let decoded = entry.strip_prefix("file://").map(percent_decode);
        let candidates = [decoded.unwrap_or_else(|| entry.clone()), percent_decode(&entry)];
        let hit = candidates.iter().find_map(|e| {
            let want = parts(e);
            let shared = |p: &Vec<String>| p.iter().zip(&want).take_while(|(a, b)| a == b).count();
            by_name.get(want.first()?)?.iter().max_by_key(|(p, _)| shared(p)).map(|(_, id)| id.to_string())
        });
        match hit {
            Some(id) => ids.push(id),
            None => missing.push(entry),
        }
    }
    let id = create_playlist(c, metadata::from_file_name(name).1.as_str(), now)?;
    let matched = add_to_playlist(c, &id, &ids, now)?;
    Ok(PlaylistImportResult { playlist_id: id, matched, missing })
}

// MARK: Collections

pub fn collections(c: &Connection) -> Result<Vec<MusicCollection>> {
    let mut st = c.prepare_cached("SELECT id, name FROM collections ORDER BY created_at DESC, rowid DESC")?;
    let heads: Vec<(String, String)> = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
    heads
        .into_iter()
        .map(|(id, name)| {
            let albums = albums_where(
                c,
                "JOIN collection_items ci ON ci.ref_id = a.id AND ci.kind = 'album' WHERE ci.collection_id = ?1 ORDER BY ci.position",
                [&id],
            )?;
            let playlists = playlists_where(
                c,
                "WHERE p.id IN (SELECT ref_id FROM collection_items WHERE kind = 'playlist' AND collection_id = ?1)",
                [&id],
            )?;
            Ok(MusicCollection { id, name, albums, playlists })
        })
        .collect()
}

pub fn create_collection(c: &Connection, name: &str, now: i64) -> Result<String> {
    let id = new_id(c, "collection")?;
    c.execute("INSERT INTO collections (id, name, created_at) VALUES (?1, ?2, ?3)", params![id, required(name)?, now])?;
    Ok(id)
}

pub fn set_collection_item(c: &Connection, id: &str, kind: CollectionItemKind, ref_id: &str, present: bool) -> Result<()> {
    let kind = match kind {
        CollectionItemKind::Album => "album",
        CollectionItemKind::Playlist => "playlist",
    };
    if present {
        c.execute(
            "INSERT OR IGNORE INTO collection_items (collection_id, kind, ref_id, position)
             VALUES (?1, ?2, ?3, (SELECT COALESCE(MAX(position), -1) + 1 FROM collection_items WHERE collection_id = ?1))",
            [id, kind, ref_id],
        )?;
    } else {
        c.execute("DELETE FROM collection_items WHERE collection_id = ?1 AND kind = ?2 AND ref_id = ?3", [id, kind, ref_id])?;
    }
    Ok(())
}

// MARK: Editing and removal

pub fn update_metadata(c: &Connection, id: &str, e: &MetadataEdit) -> Result<Track> {
    db::track(c, id)?;
    let title = required(&e.title)?;
    let artist = if e.artist.trim().is_empty() { "Unknown Artist" } else { e.artist.trim() };
    let album_artist = if e.album_artist.trim().is_empty() { artist } else { e.album_artist.trim() };
    c.execute(
        "UPDATE tracks SET title=?2, artist=?3, artist_id=?4, album=?5, album_id=?6, album_artist=?7, genre=?8, year=?9,
            track_no=?10, disc_no=?11 WHERE id=?1",
        params![
            id, title, artist, local_artist_id(artist), e.album.trim(), local_album_id(&e.album, album_artist),
            album_artist, e.genre.trim(), e.year, e.track_no, e.disc_no
        ],
    )?;
    db::index(c, id)?;
    db::track(c, id)
}

/// Applies to the whole album when the track has one, like the embedded art does.
pub fn set_artwork(c: &Connection, root: &Path, id: &str, data: &[u8]) -> Result<Track> {
    let t = db::track(c, id)?;
    let rel = store_artwork(root, data)?;
    c.execute(
        "UPDATE tracks SET artwork = ?1 WHERE id = ?2 OR (?3 != '' AND album_id = ?3)",
        params![rel, id, t.album_id],
    )?;
    if let Some(old) = t.artwork {
        remove_unused_artwork(c, root, &old)?;
    }
    db::track(c, id)
}

fn remove_unused_artwork(c: &Connection, root: &Path, rel: &str) -> Result<()> {
    let used: bool = c.query_row("SELECT EXISTS (SELECT 1 FROM tracks WHERE artwork = ?1)", [rel], |r| r.get(0))?;
    if !used && rel.starts_with("Artwork/") {
        let _ = fs::remove_file(root.join(rel));
    }
    Ok(())
}

/// Removes a track, its file, and its place in playlists and history.
pub fn delete_track(c: &Connection, root: &Path, id: &str) -> Result<()> {
    let t = db::track(c, id)?;
    c.execute("DELETE FROM tracks WHERE id = ?1", [id])?;
    c.execute("DELETE FROM tracks_fts WHERE id = ?1", [id])?;
    let _ = fs::remove_file(root.join(&t.file_path));
    if let Some(a) = &t.artwork {
        remove_unused_artwork(c, root, a)?;
    }
    Ok(())
}

/// Groups of tracks with the same title and artist and near-equal length:
/// different files of one recording, which the exact-content check can't catch.
pub fn duplicates(c: &Connection) -> Result<Vec<Vec<Track>>> {
    let mut groups: HashMap<(String, String), Vec<Track>> = HashMap::new();
    for t in tracks_where(c, "ORDER BY t.duration_ms", [])? {
        groups.entry((normalize(&t.title), normalize(&t.artist))).or_default().push(t);
    }
    let mut out = vec![];
    for (_, g) in groups {
        let mut run: Vec<Track> = vec![];
        for t in g {
            if run.last().is_some_and(|l| t.duration_ms - l.duration_ms > 2_000) {
                out.push(std::mem::take(&mut run));
            }
            run.push(t);
        }
        out.push(run);
    }
    out.retain(|g| g.len() > 1);
    // Best quality first, so the keeper is obvious.
    let lossless = |t: &Track| matches!(t.format.as_str(), "FLAC" | "WAV" | "AIFF");
    for g in &mut out {
        g.sort_by_key(|t| std::cmp::Reverse((lossless(t), t.bitrate_kbps)));
    }
    out.sort_by(|a, b| a[0].title.to_lowercase().cmp(&b[0].title.to_lowercase()));
    Ok(out)
}

// MARK: Saving

pub fn set_liked(c: &Connection, id: &str, liked: bool, now: i64) -> Result<Track> {
    c.execute("UPDATE tracks SET liked_at = ?2 WHERE id = ?1", params![id, liked.then_some(now)])?;
    db::track(c, id)
}

pub fn set_album_saved(c: &Connection, id: &str, saved: bool, now: i64) -> Result<()> {
    if saved {
        c.execute("INSERT OR IGNORE INTO liked_albums (id, saved_at) VALUES (?1, ?2)", params![id, now])?;
    } else {
        c.execute("DELETE FROM liked_albums WHERE id = ?1", [id])?;
    }
    Ok(())
}

pub fn set_artist_saved(c: &Connection, id: &str, saved: bool, now: i64) -> Result<()> {
    if saved {
        c.execute("INSERT OR IGNORE INTO liked_artists (id, saved_at) VALUES (?1, ?2)", params![id, now])?;
    } else {
        c.execute("DELETE FROM liked_artists WHERE id = ?1", [id])?;
    }
    Ok(())
}

pub fn dir_size(path: PathBuf) -> u64 {
    fs::read_dir(path)
        .map(|d| d.flatten().filter_map(|e| e.metadata().ok()).filter(|m| m.is_file()).map(|m| m.len()).sum())
        .unwrap_or(0)
}
