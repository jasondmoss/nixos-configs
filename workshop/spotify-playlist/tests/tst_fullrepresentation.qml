/*
    Tests for FullRepresentation.qml with a fake applet.

    The desktop opens a widget's context menu only when a right-click falls
    through the widget to the containment. Qt Quick Controls panes (Page,
    PlasmaExtras.Representation, PlasmoidHeading, ScrollView) accept every
    mouse button and swallowed it, so the widget had no menu. The MouseArea
    under the widget stands in for the containment.

    QML_IMPORT_PATH=/run/current-system/sw/lib/qt-6/qml QT_QPA_PLATFORM=offscreen \
        qmltestrunner -input tests/tst_fullrepresentation.qml

    i18n() is not defined outside Plasma, so expect ReferenceError warnings.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtTest

import "../package/contents/ui"

Item {
    id: root

    width: 400
    height: 640

    MouseArea {
        id: containment

        property int rightClicks: 0

        anchors.fill: parent
        acceptedButtons: Qt.RightButton
        onPressed: rightClicks++
    }

    QtObject {
        id: fakePlayer

        property string track: "Two"
        property string artist: "Band B"
        property string artUrl: ""
        property double length: 180000000
        property double position: 60000000
        property bool canSeek: true
        property bool canGoNext: true
        property bool canGoPrevious: true
        property bool canControl: true
        property double volume: 0.5
    }

    QtObject {
        id: fakeController

        property int currentIndex: 1
        property bool playing: true
        property bool isAd: false
        property int queuedAfterAd: -1
        property bool following: true

        function playIndex(i) {}
        function previous() {}
        function next() {}
        function togglePlay() {}
    }

    QtObject {
        id: fakeApplet

        property var controller: fakeController
        property QtObject spotify: fakePlayer
        property string coverUrl: ""
        property string playlistName: "Test Playlist"
        property string playlistOwner: "Someone"
        property string errorText: ""
        property bool loading: false
        property var tracks: {
            const t = [];
            for (let i = 0; i < 30; i++) {
                t.push({ uri: "spotify:track:" + i, title: "Track " + i, artist: "Band", duration: 200000,
                         playable: true });
            }
            return t;
        }
        property int showCalls: 0

        function refresh() {}
        function startSpotify() {}
        function showSpotify() {
            showCalls++;
        }
    }

    FullRepresentation {
        id: full

        width: root.width
        height: root.height
        applet: fakeApplet
    }

    TestCase {
        name: "FullRepresentation"
        when: windowShown

        // The header's Show Spotify button: a flat ToolButton with Spotify's
        // icon (the footer's Start Spotify button is not flat).
        function showButton(item) {
            for (const child of item.children) {
                if (child.icon && child.icon.name === "spotify-client" && child.flat === true) {
                    return child;
                }
                const found = showButton(child);
                if (found) {
                    return found;
                }
            }
            return null;
        }

        function rightClick(x, y) {
            containment.rightClicks = 0;
            mousePress(root, x, y, Qt.RightButton);
            mouseRelease(root, x, y, Qt.RightButton);
            return containment.rightClicks;
        }

        function init() {
            fakeApplet.spotify = fakePlayer;
            fakeApplet.showCalls = 0;
            waitForRendering(full);
        }

        function test_rightClickReachesDesktop_data() {
            return [
                { tag: "header title", x: 200, y: 20 },
                { tag: "track row", x: 200, y: 320 },
                { tag: "footer, beside the buttons", x: 20, y: 620 },
            ];
        }

        function test_rightClickReachesDesktop(data) {
            compare(rightClick(data.x, data.y), 1);
        }

        function test_rightClickOnButtonReachesDesktop() {
            const button = showButton(full);
            verify(button);
            const p = button.mapToItem(root, button.width / 2, button.height / 2);
            compare(rightClick(p.x, p.y), 1);
        }

        function test_showSpotifyButton() {
            const button = showButton(full);
            verify(button);
            verify(button.visible);
            mouseClick(button);
            compare(fakeApplet.showCalls, 1);
        }

        function test_showSpotifyButtonHiddenWithoutSpotify() {
            fakeApplet.spotify = null;
            const button = showButton(full);
            verify(button);
            verify(!button.visible);
        }
    }
}
