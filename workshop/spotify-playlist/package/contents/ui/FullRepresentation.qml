/*
    The widget body: playlist header, scrollable track list, and a footer with
    the track Spotify is on, a seek bar and the playback buttons.

    Plain layouts on purpose, not PlasmaExtras.Representation, PlasmoidHeading
    or ScrollView: those are Qt Quick Controls panes, which accept every mouse
    button, so a right-click never reached the desktop and the widget had no
    context menu. Buttons, sliders, list rows and labels let it through.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.extras as PlasmaExtras
import org.kde.kirigami as Kirigami
import org.kde.coreaddons as KCoreAddons

ColumnLayout {
    id: full

    // main.qml's PlasmoidItem
    required property var applet

    readonly property var controller: applet.controller
    readonly property QtObject player: applet.spotify
    readonly property double length: player ? player.length : 0
    readonly property double position: player ? player.position : 0
    readonly property bool hasTrack: player !== null && player.track !== ""

    function formatUs(us: double): string {
        return KCoreAddons.Format.formatDuration(Math.max(0, us) / 1000, KCoreAddons.FormatTypes.FoldHours);
    }

    Layout.minimumWidth: Kirigami.Units.gridUnit * 16
    Layout.minimumHeight: Kirigami.Units.gridUnit * 20
    Layout.preferredWidth: Kirigami.Units.gridUnit * 22
    Layout.preferredHeight: Kirigami.Units.gridUnit * 32

    spacing: 0

    // Header
    RowLayout {
        Layout.fillWidth: true
        Layout.margins: Kirigami.Units.smallSpacing
        spacing: Kirigami.Units.largeSpacing

        Image {
            Layout.preferredWidth: Kirigami.Units.gridUnit * 3.5
            Layout.preferredHeight: Kirigami.Units.gridUnit * 3.5
            source: full.applet.coverUrl
            sourceSize.width: width * Screen.devicePixelRatio
            sourceSize.height: height * Screen.devicePixelRatio
            fillMode: Image.PreserveAspectCrop
            asynchronous: true

            Kirigami.Icon {
                anchors.fill: parent
                visible: parent.status !== Image.Ready
                source: "media-playlist-play"
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            Kirigami.Heading {
                Layout.fillWidth: true
                level: 4
                text: full.applet.playlistName || i18n("Spotify Playlist")
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                visible: text !== ""
                text: full.applet.playlistOwner
                textFormat: Text.PlainText
                elide: Text.ElideRight
                opacity: 0.7
            }

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                visible: text !== ""
                text: full.applet.errorText && full.applet.tracks.length > 0
                    ? full.applet.errorText
                    : full.applet.tracks.length > 0
                        ? i18np("%1 track", "%1 tracks", full.applet.tracks.length)
                        : ""
                textFormat: Text.PlainText
                color: full.applet.errorText ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                elide: Text.ElideRight
                opacity: full.applet.errorText ? 1 : 0.7
                font: Kirigami.Theme.smallFont
            }
        }

        ColumnLayout {
            Layout.alignment: Qt.AlignTop
            spacing: 0

            // Spotify's window is hidden by a KWin rule; this brings it up.
            PlasmaComponents3.ToolButton {
                visible: full.player !== null
                icon.name: "spotify-client"
                onClicked: full.applet.showSpotify()
                display: PlasmaComponents3.AbstractButton.IconOnly
                text: i18n("Show Spotify")
                PlasmaComponents3.ToolTip.text: text
                PlasmaComponents3.ToolTip.visible: hovered
                PlasmaComponents3.ToolTip.delay: Kirigami.Units.toolTipDelay
            }

            PlasmaComponents3.ToolButton {
                icon.name: "view-refresh"
                enabled: !full.applet.loading
                onClicked: full.applet.refresh()
                display: PlasmaComponents3.AbstractButton.IconOnly
                text: i18n("Reload track list")
                PlasmaComponents3.ToolTip.text: text
                PlasmaComponents3.ToolTip.visible: hovered
                PlasmaComponents3.ToolTip.delay: Kirigami.Units.toolTipDelay
            }
        }
    }

    Kirigami.Separator {
        Layout.fillWidth: true
    }

    ListView {
        id: list

        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        reuseItems: true
        QQC2.ScrollBar.vertical: PlasmaComponents3.ScrollBar {}
        model: full.applet.tracks
        keyNavigationEnabled: true

        delegate: TrackDelegate {
            width: ListView.view.width
            current: index === full.controller.currentIndex
            playing: current && full.controller.playing
            onClicked: full.controller.playIndex(index)
        }

        // Keep the playing track in view. The list may fill after Spotify's
        // track is matched, so scroll again when the row count changes.
        function showCurrent() {
            const i = full.controller.currentIndex;
            if (i >= 0 && i < count) {
                positionViewAtIndex(i, ListView.Contain);
            }
        }

        onCountChanged: Qt.callLater(showCurrent)

        Connections {
            target: full.controller

            function onCurrentIndexChanged() {
                Qt.callLater(list.showCurrent);
            }
        }

        Loader {
            anchors.centerIn: parent
            width: parent.width - Kirigami.Units.gridUnit * 2
            active: list.count === 0
            sourceComponent: PlasmaExtras.PlaceholderMessage {
                iconName: full.applet.errorText ? "dialog-warning" : "media-playlist-play"
                text: full.applet.loading ? i18n("Loading playlist…")
                    : full.applet.errorText || i18n("This playlist is empty")
            }
        }
    }

    Kirigami.Separator {
        Layout.fillWidth: true
    }

    // Footer
    ColumnLayout {
        Layout.fillWidth: true
        Layout.margins: Kirigami.Units.smallSpacing
        spacing: Kirigami.Units.smallSpacing

        // Spotify isn't running
        RowLayout {
            Layout.fillWidth: true
            visible: full.player === null

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                text: i18n("Spotify isn't running. Pick a track or start it.")
                wrapMode: Text.Wrap
                opacity: 0.7
            }

            PlasmaComponents3.Button {
                icon.name: "spotify-client"
                text: i18n("Start Spotify")
                onClicked: full.applet.startSpotify()
            }
        }

        // The track Spotify is on
        RowLayout {
            Layout.fillWidth: true
            visible: full.hasTrack
            spacing: Kirigami.Units.largeSpacing

            Image {
                Layout.preferredWidth: Kirigami.Units.gridUnit * 2.5
                Layout.preferredHeight: Kirigami.Units.gridUnit * 2.5
                source: full.player ? full.player.artUrl : ""
                sourceSize.width: width * Screen.devicePixelRatio
                sourceSize.height: height * Screen.devicePixelRatio
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                PlasmaComponents3.Label {
                    Layout.fillWidth: true
                    text: full.player ? full.player.track : ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.bold: true
                }

                PlasmaComponents3.Label {
                    Layout.fillWidth: true
                    text: full.player ? full.player.artist : ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    opacity: 0.7
                }

                PlasmaComponents3.Label {
                    Layout.fillWidth: true
                    visible: full.controller.currentIndex < 0
                    text: !full.controller.isAd ? i18n("Not from this playlist")
                        : full.controller.queuedAfterAd >= 0
                            ? i18n("Ad. Then: %1", full.applet.tracks[full.controller.queuedAfterAd].title)
                            : i18n("Ad")
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    opacity: 0.7
                    font: Kirigami.Theme.smallFont
                }
            }
        }

        // Seek bar
        RowLayout {
            Layout.fillWidth: true
            visible: full.hasTrack && full.length > 0
            spacing: Kirigami.Units.smallSpacing

            PlasmaComponents3.Label {
                text: full.formatUs(seek.value)
                font: Kirigami.Theme.smallFont
                opacity: 0.7
            }

            PlasmaComponents3.Slider {
                id: seek
                Layout.fillWidth: true
                from: 0
                to: Math.max(1, full.length)
                stepSize: 5000000
                enabled: full.player !== null && full.player.canSeek
                onMoved: queuedSeek.restart()

                Binding on value {
                    value: full.position
                    when: !seek.pressed && !queuedSeek.running
                    restoreMode: Binding.RestoreNone
                }
            }

            PlasmaComponents3.Label {
                text: "-" + full.formatUs(full.length - seek.value)
                font: Kirigami.Theme.smallFont
                opacity: 0.7
            }

            // Batch slider drags into one SetPosition, like Plasma's Media Player widget.
            Timer {
                id: queuedSeek
                interval: 100
                onTriggered: {
                    if (full.player && full.player.canSeek) {
                        full.player.position = seek.value;
                    }
                }
            }
        }

        // Playback buttons and volume
        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing

            Item {
                Layout.fillWidth: true
            }

            PlasmaComponents3.ToolButton {
                icon.name: "media-skip-backward"
                icon.width: Kirigami.Units.iconSizes.medium
                icon.height: Kirigami.Units.iconSizes.medium
                enabled: full.player !== null && !full.controller.isAd
                    && (full.player.canGoPrevious || full.controller.following)
                display: PlasmaComponents3.AbstractButton.IconOnly
                text: i18nc("Play previous track", "Previous")
                onClicked: full.controller.previous()
            }

            PlasmaComponents3.ToolButton {
                icon.name: full.controller.playing ? "media-playback-pause" : "media-playback-start"
                icon.width: Kirigami.Units.iconSizes.large
                icon.height: Kirigami.Units.iconSizes.large
                enabled: full.applet.tracks.length > 0 || full.hasTrack
                display: PlasmaComponents3.AbstractButton.IconOnly
                text: full.controller.playing ? i18nc("Pause playback", "Pause") : i18nc("Start playback", "Play")
                onClicked: full.controller.togglePlay()
            }

            PlasmaComponents3.ToolButton {
                icon.name: "media-skip-forward"
                icon.width: Kirigami.Units.iconSizes.medium
                icon.height: Kirigami.Units.iconSizes.medium
                enabled: full.player !== null && !full.controller.isAd
                    && (full.player.canGoNext || full.controller.following)
                display: PlasmaComponents3.AbstractButton.IconOnly
                text: i18nc("Play next track", "Next")
                onClicked: full.controller.next()
            }

            Item {
                Layout.fillWidth: true
            }

            Kirigami.Icon {
                Layout.preferredWidth: Kirigami.Units.iconSizes.small
                Layout.preferredHeight: Kirigami.Units.iconSizes.small
                visible: volume.visible
                source: volume.value <= 0 ? "audio-volume-muted"
                    : volume.value < 0.34 ? "audio-volume-low"
                    : volume.value < 0.67 ? "audio-volume-medium" : "audio-volume-high"
            }

            PlasmaComponents3.Slider {
                id: volume
                Layout.preferredWidth: Kirigami.Units.gridUnit * 5
                visible: full.player !== null && full.player.canControl
                from: 0
                to: 1
                stepSize: 0.05
                onMoved: {
                    if (full.player) {
                        full.player.volume = value;
                    }
                }

                Binding on value {
                    value: full.player ? full.player.volume : 0
                    when: !volume.pressed
                    restoreMode: Binding.RestoreNone
                }
            }
        }
    }
}
