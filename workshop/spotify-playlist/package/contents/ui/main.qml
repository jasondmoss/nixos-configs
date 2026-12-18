/*
    Spotify Playlist — one Spotify playlist as a scrollable track list, with
    playback controls for the Spotify desktop app.

    - Track list: fetched from the playlist's public embed page
      (contents/code/playlist.js says why not the Web API), every
      refreshHours, on a settings change and from the refresh button.
    - Playback: the Spotify app over MPRIS, through Plasma's own MPRIS model
      (the one the Media Player widget uses). Clicking a track opens its
      spotify:track: URI in Spotify; PlaylistPlayer.qml keeps playback in the
      playlist, since a free account can't start a playlist at a given track.
      Spotify's raw metadata is read over D-Bus as well, for track IDs and to
      recognise ads, which the widget lets play out.
    - Spotify not running: the first click starts it through the spotify:
      link handler and opens the track once its player appears.
    - Spotify's window is kept minimized and off the taskbar by a KWin rule
      (~/.config/kwinrulesrc, "Spotify (hidden; …)"); "Show Spotify" brings it
      up through a KWin script, since Wayland ignores Spotify's MPRIS Raise.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.mpris as Mpris
import org.kde.plasma.workspace.dbus as DBus

import "../code/playlist.js" as Playlist

PlasmoidItem {
    id: root

    readonly property string playlistId: Playlist.playlistId(Plasmoid.configuration.playlistUrl)
    property string playlistName: ""
    property string playlistOwner: ""
    property string coverUrl: ""
    property var tracks: []
    property bool loading: false
    property string errorText: ""
    property date fetchedAt
    property int _request: 0

    readonly property QtObject spotify: playerFinder.player
    // Raw MPRIS metadata for mpris:trackid / xesam:url (see PlaylistPlayer.qml).
    readonly property var spotifyMetadata: spotify && spotifyProps.properties.Metadata
        ? spotifyProps.properties.Metadata : ({})
    readonly property alias controller: controller

    switchWidth: Kirigami.Units.gridUnit * 14
    switchHeight: Kirigami.Units.gridUnit * 16

    toolTipMainText: spotify && spotify.track ? spotify.track : (playlistName || i18n("Spotify Playlist"))
    toolTipSubText: spotify && spotify.track ? spotify.artist
        : (playlistOwner ? i18n("Playlist by %1", playlistOwner) : "")

    function refresh() {
        retry.stop();
        if (!playlistId) {
            errorText = i18n("Set a Spotify playlist link in the widget's settings.");
            tracks = [];
            playlistName = "";
            playlistOwner = "";
            coverUrl = "";
            return;
        }
        const request = ++_request;
        const id = playlistId;
        loading = true;
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || request !== root._request) {
                return;
            }
            root.loading = false;
            if (xhr.status === 404) {
                root.errorText = i18n("Spotify has no playlist with this link.");
                return;
            }
            if (xhr.status !== 200) {
                root.errorText = xhr.status === 0
                    ? i18n("Couldn't reach Spotify.")
                    : i18n("Spotify answered with HTTP %1.", xhr.status);
                retry.start();
                return;
            }
            try {
                const parsed = Playlist.parseEmbed(xhr.responseText);
                root.playlistName = parsed.name;
                root.playlistOwner = parsed.owner;
                root.coverUrl = parsed.cover;
                root.tracks = parsed.tracks;
                root.fetchedAt = new Date();
                root.errorText = "";
            } catch (e) {
                // Keep the last good list; Spotify changed its page or the ID is wrong.
                root.errorText = i18n("Couldn't read the playlist page (%1).", e.message);
                console.warn("spotifyplaylist:", id, e.message);
            }
        };
        xhr.open("GET", Playlist.embedUrl(id));
        xhr.send();
    }

    property bool _showWhenReady: false

    // Starts Spotify without playing anything; the KWin rule keeps it hidden.
    function startSpotify() {
        Qt.openUrlExternally("spotify:");
    }

    function showSpotify() {
        if (spotify) {
            runKWinScript("show-spotify-window.js");
        } else {
            _showWhenReady = true;
            startSpotify();
        }
    }

    function openPlaylistInSpotify() {
        if (!playlistId) {
            return;
        }
        Qt.openUrlExternally(Playlist.playlistUri(playlistId));
        if (spotify) {
            showDelay.restart();
        } else {
            _showWhenReady = true;
        }
    }

    function runKWinScript(fileName: string) {
        kwinScript.run(fileName);
    }

    KWinScript {
        id: kwinScript
    }

    // Spotify needs a moment after its player appears (or after opening a
    // link) before its window is there to show.
    Timer {
        id: showDelay
        interval: 2500
        onTriggered: root.runKWinScript("show-spotify-window.js")
    }

    onSpotifyChanged: {
        if (spotify && _showWhenReady) {
            _showWhenReady = false;
            showDelay.restart();
        }
    }

    onPlaylistIdChanged: refresh()
    Component.onCompleted: refresh()

    Timer {
        id: periodic
        interval: Math.max(1, Plasmoid.configuration.refreshHours) * 3600000
        repeat: true
        running: true
        onTriggered: root.refresh()
    }

    // Network down at login, or a hiccup: try again shortly instead of waiting hours.
    Timer {
        id: retry
        interval: 60000
        onTriggered: root.refresh()
    }

    Mpris.Mpris2Model {
        id: mpris2Model
    }

    // The MPRIS model lists every player plus the "multiplexer" entry Plasma
    // uses for media keys; only Spotify's own entry is wanted.
    Instantiator {
        id: playerFinder

        property QtObject player: null

        function pick() {
            let found = null;
            for (let i = 0; i < count && !found; ++i) {
                const entry = objectAt(i);
                if (entry && !entry.isMultiplexer && entry.container
                        && (entry.desktopEntry.toLowerCase().startsWith("spotify")
                            || entry.identity.toLowerCase() === "spotify")) {
                    found = entry.container;
                }
            }
            if (player !== found) {
                player = found;
            }
        }

        model: mpris2Model
        delegate: QtObject {
            required property QtObject container
            required property string desktopEntry
            required property string identity
            required property bool isMultiplexer

            onDesktopEntryChanged: Qt.callLater(playerFinder.pick)
            onIdentityChanged: Qt.callLater(playerFinder.pick)
        }
        onObjectAdded: Qt.callLater(pick)
        onObjectRemoved: Qt.callLater(pick)
    }

    function dbusText(value: var): string {
        if (value === undefined || value === null) {
            return "";
        }
        return String(value.value !== undefined ? value.value : value);
    }

    DBus.Properties {
        id: spotifyProps
        busType: DBus.BusType.Session
        service: root.spotify ? "org.mpris.MediaPlayer2.spotify" : ""
        path: "/org/mpris/MediaPlayer2"
        iface: "org.mpris.MediaPlayer2.Player"
    }

    PlaylistPlayer {
        id: controller
        player: root.spotify
        trackId: root.dbusText(root.spotifyMetadata["mpris:trackid"])
        trackUrl: root.dbusText(root.spotifyMetadata["xesam:url"])
        tracks: root.tracks
        keepInPlaylist: Plasmoid.configuration.keepInPlaylist
        onLaunchRequested: uri => Qt.openUrlExternally(uri)

        // Carry following over plasmashell restarts (see PlaylistPlayer.qml).
        Component.onCompleted: restoreFollowing = Plasmoid.configuration.followingPlaylist
        onFollowingChanged: root.saveFollowing()
        onRestoreFollowingChanged: root.saveFollowing()
    }

    function saveFollowing() {
        if (!controller.restoreFollowing && Plasmoid.configuration.followingPlaylist !== controller.following) {
            Plasmoid.configuration.followingPlaylist = controller.following;
        }
    }

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: i18n("Show Spotify")
            icon.name: "spotify-client"
            onTriggered: root.showSpotify()
        },
        PlasmaCore.Action {
            text: i18n("Open Playlist in Spotify")
            icon.name: "media-playlist-play"
            enabled: root.playlistId !== ""
            onTriggered: root.openPlaylistInSpotify()
        },
        PlasmaCore.Action {
            text: i18n("Reload Track List")
            icon.name: "view-refresh"
            onTriggered: root.refresh()
        }
    ]

    compactRepresentation: MouseArea {
        hoverEnabled: true
        onClicked: root.expanded = !root.expanded

        Kirigami.Icon {
            anchors.fill: parent
            source: "spotify-client"
            fallback: "media-playlist-play"
            active: parent.containsMouse
        }
    }

    fullRepresentation: FullRepresentation {
        applet: root
    }
}
