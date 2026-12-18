/*
    PlaylistPlayer — walks the Spotify desktop app through one playlist over MPRIS.

    Without Premium there is no Web API playback, so the only way to start a
    chosen track is MPRIS OpenUri with its spotify:track: URI. Spotify then
    plays that track on its own, outside the playlist, and carries on with
    autoplay picks afterwards. So the widget keeps its own place in the list:

    - Clicking a track opens it and sets `following`; so does pressing play or
      pause while Spotify is on a playlist track (resuming a paused one, say).
    - While following, the widget's previous/next buttons open the neighbouring
      playlist tracks, and when Spotify moves to a track that isn't in the
      playlist right after one of ours finished (or stops at its end), the next
      playlist track is opened.
    - Spotify moving to another track before ours finished means the user chose
      something else (or skipped in Spotify), so following ends there.
    - Ads are left alone: while one plays, nothing is opened or skipped, and the
      next playlist track (or a track clicked meanwhile) is opened after it.

    When Spotify plays the playlist by itself (started from the app), the
    highlight follows it and next/previous are passed straight to Spotify.

    `following` lives in memory, so main.qml saves it in the widget's config and
    hands it back as `restoreFollowing` after plasmashell restarts. It is taken
    up again only if Spotify is then on a playlist track.

    Kept apart from the UI so tests/tst_playlistplayer.qml can drive it with a
    fake player.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import org.kde.plasma.private.mpris as Mpris

import "../code/playlist.js" as Playlist

Item {
    id: controller

    // Spotify's MPRIS PlayerContainer, or null while it isn't running.
    property QtObject player: null
    // mpris:trackid and xesam:url of Spotify's current item. Plasma's container
    // doesn't expose them, so main.qml reads them over D-Bus. They identify
    // tracks exactly and tell ads apart; without them matching falls back to
    // title and artist.
    property string trackId: ""
    property string trackUrl: ""
    // [{ uri, title, artist, duration (ms), playable }] from Playlist.parseEmbed().
    property var tracks: []
    // Plasmoid.configuration.keepInPlaylist
    property bool keepInPlaylist: true

    // Playlist index of the track Spotify is on, -1 when it isn't from this playlist.
    property int currentIndex: -1
    // True while the widget is walking Spotify through the playlist.
    property bool following: false
    // Set at start-up when the widget was following before plasmashell
    // restarted: following resumes once Spotify is seen on a playlist track.
    property bool restoreFollowing: false
    // Playlist index to open once the current ad ends, -1 for none.
    property int queuedAfterAd: -1

    readonly property bool playing: player !== null && player.playbackStatus === Mpris.PlaybackStatus.Playing
    readonly property bool isAd: player !== null && Playlist.isAdFromMpris(trackId, trackUrl)

    // Spotify isn't running: the caller starts it with this URI. The track is
    // opened over MPRIS once Spotify's player shows up.
    signal launchRequested(string uri)

    // A move off the playlist counts as "our track finished" when the track got
    // this close to its end (µs). Progress is sampled once a second.
    property real endSlackTrackChange: 8000000
    // Same for Spotify stopping or pausing on its own at the end of a track.
    property real endSlackStopped: 3000000
    // How long a requested track may take to appear before other metadata counts.
    property int settleMs: 5000
    // A requested launch is dropped when Spotify takes longer than this to appear.
    property int launchTimeoutMs: 60000
    // Wait after Spotify's player appears before opening the track in it.
    property alias launchSettleMs: launchSettle.interval
    // Title, artist, length and track ID arrive through two D-Bus listeners;
    // let them all land before treating them as one change.
    property alias metadataDebounceMs: metadataDebounce.interval

    // The MPRIS calls, as replaceable functions: tests swap in a fake player,
    // and QML can't declare a method called OpenUri on one.
    property var callOpenUri: uri => controller.player.OpenUri(uri)
    property var callNext: () => controller.player.Next()
    property var callPrevious: () => controller.player.Previous()
    property var callPlayPause: () => controller.player.PlayPause()

    property int _pendingIndex: -1
    property double _pendingSince: 0
    property string _launchUri: ""
    property double _launchSince: 0
    property string _key: ""
    property double _progressUs: 0
    property double _lengthUs: 0
    property bool _positionWorks: false
    property bool _queuedByClick: false

    function playIndex(index: int) {
        const track = tracks[index];
        if (!track || !track.playable) {
            return;
        }
        following = keepInPlaylist;
        if (isAd) {
            queuedAfterAd = index; // never cut an ad short
            _queuedByClick = true;
            return;
        }
        _pendingIndex = index;
        _pendingSince = Date.now();
        if (player && player.canControl) {
            callOpenUri(track.uri);
        } else {
            _launchUri = track.uri;
            _launchSince = Date.now();
            launchRequested(track.uri);
        }
    }

    function next() {
        if (isAd) {
            return;
        }
        if (following && currentIndex >= 0) {
            const n = Playlist.playableFrom(tracks, currentIndex + 1, 1);
            if (n >= 0) {
                playIndex(n);
                return;
            }
            following = false;
        }
        if (player && player.canGoNext) {
            callNext();
        }
    }

    function previous() {
        if (!player || isAd) {
            return;
        }
        // Like other players: restart the track unless it has only just begun.
        if (player.canSeek && player.position > 3000000) {
            player.position = 0;
            return;
        }
        if (following && currentIndex > 0) {
            const p = Playlist.playableFrom(tracks, currentIndex - 1, -1);
            if (p >= 0) {
                playIndex(p);
                return;
            }
        }
        if (player.canGoPrevious) {
            callPrevious();
        }
    }

    function togglePlay() {
        if (player && player.track !== "" && (player.canPause || player.canPlay)) {
            // Play pressed here on a playlist track: carry on through the playlist.
            if (currentIndex >= 0 && !isAd && keepInPlaylist) {
                following = true;
            }
            callPlayPause();
            return;
        }
        const first = Playlist.playableFrom(tracks, Math.max(currentIndex, 0), 1);
        if (first >= 0) {
            playIndex(first);
        }
    }

    function _keyOf(): string {
        if (!player) {
            return "";
        }
        return (trackId || "") + "\u0001" + player.track + "\u0001" + player.artist;
    }

    function _rematch() {
        if (!player || isAd) {
            currentIndex = -1;
            return;
        }
        const byId = Playlist.indexOfUri(tracks, Playlist.trackUriFromMpris(trackId, trackUrl));
        currentIndex = byId >= 0 ? byId : Playlist.findTrack(tracks, player.track, player.artist, player.length);
        _decideRestore();
    }

    // Decided on the first real track Spotify is seen on; ads and an empty
    // player (Spotify still starting) are waited out.
    function _decideRestore() {
        if (!restoreFollowing || !player || isAd || tracks.length === 0 || player.track === "") {
            return;
        }
        if (currentIndex >= 0) {
            following = keepInPlaylist;
        }
        restoreFollowing = false;
    }

    function _metadataChanged() {
        if (!player) {
            return;
        }
        const key = _keyOf();
        if (key === _key) {
            _lengthUs = player.length;
            return;
        }
        const previousIndex = currentIndex;
        const finished = _lengthUs > 0 && _progressUs >= _lengthUs - endSlackTrackChange;
        _key = key;
        _progressUs = 0;
        _lengthUs = player.length;
        _rematch();

        if (isAd) {
            // Let Spotify play it; remember where the playlist goes on.
            if (_pendingIndex >= 0) {
                queuedAfterAd = _pendingIndex;
                _queuedByClick = true;
                _pendingIndex = -1;
            } else if (following && keepInPlaylist && queuedAfterAd < 0 && previousIndex >= 0 && finished) {
                queuedAfterAd = Playlist.playableFrom(tracks, previousIndex + 1, 1);
            }
            return;
        }
        if (queuedAfterAd >= 0) {
            const wanted = queuedAfterAd;
            const byClick = _queuedByClick;
            queuedAfterAd = -1;
            _queuedByClick = false;
            if (currentIndex !== wanted && (following || byClick)) {
                playIndex(wanted);
            }
            return;
        }
        if (_pendingIndex >= 0) {
            // Spotify may pass through other metadata while it loads the requested track.
            if (currentIndex !== _pendingIndex && Date.now() - _pendingSince < settleMs) {
                return;
            }
            _pendingIndex = -1;
        }
        if (currentIndex >= 0 || !following) {
            return;
        }
        if (keepInPlaylist && previousIndex >= 0 && finished) {
            const n = Playlist.playableFrom(tracks, previousIndex + 1, 1);
            if (n >= 0) {
                playIndex(n);
                return;
            }
        }
        following = false;
    }

    function _checkStoppedAtEnd() {
        if (!player || playing || isAd || !following || currentIndex < 0 || _pendingIndex >= 0) {
            return;
        }
        if (_lengthUs > 0 && _progressUs >= _lengthUs - endSlackStopped) {
            const n = Playlist.playableFrom(tracks, currentIndex + 1, 1);
            if (n >= 0) {
                playIndex(n);
            } else {
                following = false;
            }
        }
    }

    function _tick(ms: int) {
        if (!player) {
            return;
        }
        // Use MPRIS Position once the player has shown it reports one; until
        // then count playing time, so a player stuck at 0 still gets "finished".
        if (player.position > 0) {
            _positionWorks = true;
        }
        _progressUs = _positionWorks ? player.position : _progressUs + ms * 1000;
        player.updatePosition();
    }

    function _openLaunchUri() {
        const uri = _launchUri;
        _launchUri = "";
        if (!player || !uri || !player.canControl || Date.now() - _launchSince > launchTimeoutMs) {
            return;
        }
        if (playing && currentIndex >= 0 && tracks[currentIndex].uri === uri) {
            return; // Spotify picked the link up itself
        }
        if (isAd) {
            queuedAfterAd = Playlist.indexOfUri(tracks, uri);
            _queuedByClick = true;
            return;
        }
        _pendingSince = Date.now();
        callOpenUri(uri);
    }

    onPlayerChanged: {
        _positionWorks = false;
        _progressUs = 0;
        _key = _keyOf();
        _lengthUs = player ? player.length : 0;
        _rematch();
        if (!player) {
            queuedAfterAd = -1;
            _queuedByClick = false;
            if (!_launchUri) {
                following = false;
            }
        } else if (_launchUri) {
            launchSettle.restart();
        }
    }

    onTracksChanged: _rematch()
    onFollowingChanged: {
        if (following) {
            restoreFollowing = false;
        }
    }
    onRestoreFollowingChanged: {
        if (restoreFollowing) {
            _rematch();
        }
    }
    onTrackIdChanged: metadataDebounce.restart()
    onTrackUrlChanged: metadataDebounce.restart()

    Connections {
        target: controller.player

        function onTrackChanged() {
            metadataDebounce.restart();
        }
        function onArtistChanged() {
            metadataDebounce.restart();
        }
        function onLengthChanged() {
            metadataDebounce.restart();
        }
        function onPlaybackStatusChanged() {
            if (!controller.playing) {
                endCheck.restart();
            }
        }
    }

    Timer {
        id: metadataDebounce
        interval: 250
        onTriggered: controller._metadataChanged()
    }

    Timer {
        id: ticker
        interval: 1000
        repeat: true
        running: controller.playing
        onTriggered: controller._tick(interval)
    }

    // Give Spotify a moment to load a following track before treating the stop as the end.
    Timer {
        id: endCheck
        interval: 1500
        onTriggered: controller._checkStoppedAtEnd()
    }

    // Spotify registers on D-Bus before it can play; wait before opening the track.
    Timer {
        id: launchSettle
        interval: 3000
        onTriggered: controller._openLaunchUri()
    }
}
