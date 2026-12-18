/*
    Tests for PlaylistPlayer.qml with a fake MPRIS player.

    QML_IMPORT_PATH=/run/current-system/sw/lib/qt-6/qml QT_QPA_PLATFORM=offscreen \
        qmltestrunner -input tests/tst_playlistplayer.qml

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtTest

import "../package/contents/ui"

TestCase {
    id: tc
    name: "PlaylistPlayer"

    readonly property int playing: 2 // Mpris.PlaybackStatus.Playing
    readonly property int paused: 3
    readonly property int stopped: 1

    readonly property var playlist: [
        { uri: "spotify:track:AAAAAAAAAAAAAAAAAAAAAA", title: "One", artist: "Band A",
          duration: 200000, playable: true },
        { uri: "spotify:track:BBBBBBBBBBBBBBBBBBBBBB", title: "Two", artist: "Band B",
          duration: 180000, playable: true },
        { uri: "spotify:track:CCCCCCCCCCCCCCCCCCCCCC", title: "Gone", artist: "Band C",
          duration: 150000, playable: false },
        { uri: "spotify:track:DDDDDDDDDDDDDDDDDDDDDD", title: "Four", artist: "Band D",
          duration: 240000, playable: true },
    ]

    Component {
        id: fakePlayerComponent

        QtObject {
            property string track: ""
            property string artist: ""
            property double length: 0
            property double position: 0
            property int playbackStatus: 1
            property double rate: 1
            property bool canControl: true
            property bool canGoNext: true
            property bool canGoPrevious: true
            property bool canSeek: true
            property bool canPlay: true
            property bool canPause: true
            property var opened: []
            property int nexts: 0
            property int previouses: 0
            property int playPauses: 0

            function openUri(uri) { opened = opened.concat([uri]); }
            function next() { ++nexts; }
            function previous() { ++previouses; }
            function playPause() { ++playPauses; }
            function updatePosition() {}
        }
    }

    Component {
        id: controllerComponent

        PlaylistPlayer {
            tracks: tc.playlist
            metadataDebounceMs: 10
            launchSettleMs: 10
            callOpenUri: uri => tc.p.openUri(uri)
            callNext: () => tc.p.next()
            callPrevious: () => tc.p.previous()
            callPlayPause: () => tc.p.playPause()
        }
    }

    property PlaylistPlayer c
    property QtObject p

    function init() {
        p = createTemporaryObject(fakePlayerComponent, tc);
        c = createTemporaryObject(controllerComponent, tc, { player: p });
    }

    // Spotify switches to a track (or ad) and the metadata settles.
    function show(id, title, artist, lengthMs) {
        c.trackId = id;
        p.track = title;
        p.artist = artist;
        p.length = lengthMs * 1000;
        p.position = 0;
        p.playbackStatus = playing;
        wait(40);
    }

    function showPlaylistTrack(i) {
        const t = playlist[i];
        show("/com/spotify/track/" + t.uri.split(":")[2], t.title, t.artist, t.duration);
    }

    function playThrough(lengthMs, atMs) {
        p.position = atMs * 1000;
        c._tick(1000);
    }

    function test_clickOpensTrackAndFollows() {
        c.playIndex(1);
        compare(p.opened, ["spotify:track:BBBBBBBBBBBBBBBBBBBBBB"]);
        verify(c.following);
        showPlaylistTrack(1);
        compare(c.currentIndex, 1);
        verify(c.following);
    }

    function test_unplayableTrackIsIgnored() {
        c.playIndex(2);
        compare(p.opened, []);
        verify(!c.following);
    }

    function test_finishedTrackContinuesInPlaylistSkippingUnplayable() {
        c.playIndex(1);
        showPlaylistTrack(1);
        playThrough(180000, 176000);
        // Spotify's autoplay picks something else
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        compare(p.opened[p.opened.length - 1], "spotify:track:DDDDDDDDDDDDDDDDDDDDDD");
        verify(c.following);
    }

    function test_choosingOtherMusicMidTrackStopsFollowing() {
        c.playIndex(0);
        showPlaylistTrack(0);
        playThrough(200000, 60000);
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Something Else", "Other", 210000);
        compare(p.opened.length, 1);
        verify(!c.following);
        compare(c.currentIndex, -1);
    }

    function test_lastTrackEndsFollowing() {
        c.playIndex(3);
        showPlaylistTrack(3);
        playThrough(240000, 239000);
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        compare(p.opened.length, 1);
        verify(!c.following);
    }

    function test_stoppedAtEndOpensNext() {
        c.playIndex(0);
        showPlaylistTrack(0);
        playThrough(200000, 199000);
        p.playbackStatus = stopped;
        tryCompare(p, "opened", ["spotify:track:AAAAAAAAAAAAAAAAAAAAAA", "spotify:track:BBBBBBBBBBBBBBBBBBBBBB"], 3000);
    }

    function test_pausedMidTrackDoesNothing() {
        c.playIndex(0);
        showPlaylistTrack(0);
        playThrough(200000, 50000);
        p.playbackStatus = paused;
        wait(1700);
        compare(p.opened.length, 1);
        verify(c.following);
    }

    function test_nextAndPreviousStayInPlaylistWhileFollowing() {
        c.playIndex(1);
        showPlaylistTrack(1);
        c.next();
        compare(p.opened[p.opened.length - 1], "spotify:track:DDDDDDDDDDDDDDDDDDDDDD");
        showPlaylistTrack(3);
        p.position = 1000000;
        c.previous();
        compare(p.opened[p.opened.length - 1], "spotify:track:BBBBBBBBBBBBBBBBBBBBBB");
        compare(p.nexts, 0);
        compare(p.previouses, 0);
    }

    function test_previousRestartsAPlayingTrack() {
        c.playIndex(1);
        showPlaylistTrack(1);
        p.position = 30000000;
        c.previous();
        compare(p.position, 0);
        compare(p.opened.length, 1);
    }

    function test_spotifyPlayingThePlaylistItselfGetsNativeButtons() {
        showPlaylistTrack(1);
        compare(c.currentIndex, 1);
        verify(!c.following);
        c.next();
        compare(p.nexts, 1);
        compare(p.opened, []);
    }

    function test_adAfterTrackPlaysOutThenPlaylistContinues() {
        c.playIndex(0);
        showPlaylistTrack(0);
        playThrough(200000, 198000);
        show("/com/spotify/ad/1234567890abcdef", "Advertisement", "", 30000);
        verify(c.isAd);
        compare(c.queuedAfterAd, 1);
        compare(p.opened.length, 1);
        // buttons and clicks don't cut the ad short
        c.next();
        c.previous();
        compare(p.nexts, 0);
        compare(p.previouses, 0);
        compare(p.opened.length, 1);
        // the ad ends; Spotify moves on to an autoplay pick
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        compare(p.opened[p.opened.length - 1], "spotify:track:BBBBBBBBBBBBBBBBBBBBBB");
        compare(c.queuedAfterAd, -1);
    }

    function test_adBeforeRequestedTrackDoesNotDropIt() {
        c.playIndex(3);
        show("spotify:ad:000000013f7b2fca", "Brand", "", 30000);
        verify(c.isAd);
        compare(c.queuedAfterAd, 3);
        // Spotify plays the requested track after the ad by itself
        showPlaylistTrack(3);
        compare(c.currentIndex, 3);
        compare(p.opened.length, 1);
        verify(c.following);
    }

    function test_clickDuringAdIsQueued() {
        show("/com/spotify/ad/1234567890abcdef", "Advertisement", "", 30000);
        c.keepInPlaylist = false;
        c.playIndex(1);
        compare(p.opened, []);
        compare(c.queuedAfterAd, 1);
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Whatever", "Other", 210000);
        compare(p.opened, ["spotify:track:BBBBBBBBBBBBBBBBBBBBBB"]);
    }

    function test_trackIdBeatsTitleMatch() {
        // Same title and artist as track 0, but a different track ID: a live version, say.
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "One", "Band A", 200000);
        compare(c.currentIndex, 0); // ID unknown to the playlist: title match is the fallback
        show("/com/spotify/track/DDDDDDDDDDDDDDDDDDDDDD", "Renamed", "Someone", 240000);
        compare(c.currentIndex, 3);
    }

    function test_launchWhenSpotifyIsNotRunning() {
        const spy = createTemporaryObject(signalSpyComponent, tc, { target: c, signalName: "launchRequested" });
        c.player = null;
        c.playIndex(1);
        compare(spy.count, 1);
        compare(spy.signalArguments[0][0], "spotify:track:BBBBBBBBBBBBBBBBBBBBBB");
        verify(c.following);
        c.player = p;
        tryCompare(p, "opened", ["spotify:track:BBBBBBBBBBBBBBBBBBBBBB"], 1000);
    }

    function test_spotifyQuittingEndsFollowing() {
        c.playIndex(1);
        showPlaylistTrack(1);
        c.player = null;
        verify(!c.following);
        compare(c.currentIndex, -1);
    }

    function test_togglePlayStartsPlaylistWhenNothingLoaded() {
        c.togglePlay();
        compare(p.opened, ["spotify:track:AAAAAAAAAAAAAAAAAAAAAA"]);
        showPlaylistTrack(0);
        c.togglePlay();
        compare(p.playPauses, 1);
    }

    // Spotify paused on a playlist track it opened on its own (or before a
    // plasmashell restart): play in the widget carries on through the playlist.
    function test_playButtonOnPlaylistTrackFollows() {
        showPlaylistTrack(1);
        p.playbackStatus = paused;
        verify(!c.following);
        c.togglePlay();
        compare(p.playPauses, 1);
        verify(c.following);
        p.playbackStatus = playing;
        playThrough(180000, 176000);
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        compare(p.opened, ["spotify:track:DDDDDDDDDDDDDDDDDDDDDD"]);
    }

    function test_playButtonOffPlaylistDoesNotFollow() {
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        c.togglePlay();
        compare(p.playPauses, 1);
        verify(!c.following);
    }

    // After a plasmashell restart: Spotify still on the playlist track.
    function test_restoredFollowingResumesOnPlaylistTrack() {
        c.restoreFollowing = true;
        verify(!c.following); // Spotify has no track yet
        showPlaylistTrack(1);
        verify(c.following);
        verify(!c.restoreFollowing);
        playThrough(180000, 176000);
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        compare(p.opened, ["spotify:track:DDDDDDDDDDDDDDDDDDDDDD"]);
    }

    function test_restoredFollowingDroppedOffPlaylist() {
        c.restoreFollowing = true;
        show("/com/spotify/track/ZZZZZZZZZZZZZZZZZZZZZZ", "Radio Pick", "Other", 210000);
        verify(!c.following);
        verify(!c.restoreFollowing);
        showPlaylistTrack(1); // later playlist tracks don't revive it
        verify(!c.following);
    }

    function test_restoredFollowingWaitsOutAnAd() {
        c.restoreFollowing = true;
        show("/com/spotify/ad/1234567890abcdef", "Advertisement", "", 30000);
        verify(c.restoreFollowing);
        showPlaylistTrack(1);
        verify(c.following);
        verify(!c.restoreFollowing);
    }

    Component {
        id: signalSpyComponent
        SignalSpy {}
    }
}
