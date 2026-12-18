/*
    Spotify playlist data for the Spotify Playlist widget.

    Track lists come from the playlist's public embed page
    (open.spotify.com/embed/playlist/<id>), which carries the whole list as the
    Next.js page state in <script id="__NEXT_DATA__">. The Web API is no use
    here: since February 2026 its development-mode apps get a playlist's items
    only for playlists the user owns, and need Premium. The embed page is not a
    documented API, so parseEmbed() throws a readable error when its shape
    changes instead of showing an empty list.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
.pragma library

// Spotify IDs are 22 base-62 characters. Accepts a playlist link, a
// spotify:playlist: URI or the bare ID; returns "" for anything else.
function playlistId(text) {
    const s = String(text || "").trim();
    const m = s.match(/playlist[/:]([0-9A-Za-z]{22})(?![0-9A-Za-z])/) || s.match(/^([0-9A-Za-z]{22})$/);
    return m ? m[1] : "";
}

function embedUrl(id) {
    return "https://open.spotify.com/embed/playlist/" + id;
}

function playlistUri(id) {
    return "spotify:playlist:" + id;
}

// Largest cover no wider than `limit` pixels, else the first one listed.
function pickCover(entity, limit) {
    const images = (entity.visualIdentity && entity.visualIdentity.image) || [];
    let best = null;
    for (const image of images) {
        if (image.maxWidth && image.maxWidth <= limit && (!best || image.maxWidth > best.maxWidth)) {
            best = image;
        }
    }
    if (best) {
        return best.url;
    }
    const sources = (entity.coverArt && entity.coverArt.sources) || [];
    return sources.length ? sources[0].url : (images.length ? images[0].url : "");
}

// Returns { name, owner, cover, tracks: [{ uri, title, artist, duration (ms), playable }] }.
function parseEmbed(html) {
    const m = String(html).match(/<script id="__NEXT_DATA__" type="application\/json">([\s\S]*?)<\/script>/);
    if (!m) {
        throw new Error("the page has no __NEXT_DATA__ block");
    }
    const data = JSON.parse(m[1]);
    const state = data && data.props && data.props.pageProps && data.props.pageProps.state;
    const entity = state && state.data && state.data.entity;
    if (!entity || !Array.isArray(entity.trackList)) {
        throw new Error("the page state has no track list");
    }
    const tracks = [];
    for (const t of entity.trackList) {
        if (!t || typeof t.uri !== "string" || !t.uri.startsWith("spotify:track:")) {
            continue; // podcast episodes and local files can't be opened by URI
        }
        tracks.push({
            uri: t.uri,
            title: String(t.title || ""),
            artist: String(t.subtitle || ""),
            duration: Number(t.duration) || 0,
            playable: t.isPlayable !== false,
        });
    }
    return {
        name: String(entity.name || entity.title || ""),
        owner: String(entity.subtitle || ""),
        cover: pickCover(entity, 300),
        tracks: tracks,
    };
}

function normalise(s) {
    let out = String(s || "").toLowerCase();
    if (out.normalize) {
        out = out.normalize("NFKC");
    }
    return out.replace(/\s+/g, " ").trim();
}

// Index of the playlist track that matches what the player reports, or -1.
// MPRIS gives title, artists joined with ", " and length in microseconds;
// the embed page gives title, artists joined with ", " and duration in ms.
// The title must match; artist and length break ties between same-titled tracks.
function findTrack(tracks, title, artist, lengthUs) {
    const wantTitle = normalise(title);
    if (!wantTitle) {
        return -1;
    }
    const wantArtist = normalise(artist);
    const firstArtist = wantArtist.split(", ")[0];
    let best = -1;
    let bestScore = 0;
    for (let i = 0; i < tracks.length; ++i) {
        const t = tracks[i];
        if (normalise(t.title) !== wantTitle) {
            continue;
        }
        const haveArtist = normalise(t.artist);
        let score = 1;
        if (wantArtist && haveArtist === wantArtist) {
            score += 4;
        } else if (firstArtist && haveArtist.split(", ").indexOf(firstArtist) >= 0) {
            score += 2;
        }
        if (lengthUs > 0 && t.duration > 0 && Math.abs(t.duration * 1000 - lengthUs) < 3000000) {
            score += 1;
        }
        if (score > bestScore) {
            best = i;
            bestScore = score;
        }
    }
    return best;
}

// Spotify's MPRIS mpris:trackid is "/com/spotify/track/<id>" (older clients:
// "spotify:track:<id>"); ads use "ad" in place of "track". xesam:url is
// https://open.spotify.com/track/<id> (or /ad/…).
function trackUriFromMpris(trackId, url) {
    const m = String(trackId || "").match(/track[/:]([0-9A-Za-z]{22})(?![0-9A-Za-z])/)
        || String(url || "").match(/\/track\/([0-9A-Za-z]{22})(?![0-9A-Za-z])/);
    return m ? "spotify:track:" + m[1] : "";
}

function isAdFromMpris(trackId, url) {
    return /(^|[:/])ad[:/]/.test(String(trackId || "")) || /open\.spotify\.com\/ad\//.test(String(url || ""));
}

function indexOfUri(tracks, uri) {
    if (!uri) {
        return -1;
    }
    for (let i = 0; i < tracks.length; ++i) {
        if (tracks[i].uri === uri) {
            return i;
        }
    }
    return -1;
}

// First playable index at or after `from` (step +1) or at or before it (step -1), or -1.
function playableFrom(tracks, from, step) {
    for (let i = from; i >= 0 && i < tracks.length; i += step) {
        if (tracks[i].playable) {
            return i;
        }
    }
    return -1;
}
