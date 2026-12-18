/*
    One playlist row: position (or a play/playing icon), title, artist, length.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import org.kde.plasma.components as PlasmaComponents3
import org.kde.kirigami as Kirigami
import org.kde.coreaddons as KCoreAddons

PlasmaComponents3.ItemDelegate {
    id: row

    required property int index
    required property var modelData
    // The track Spotify is on, and whether it is playing right now.
    property bool current: false
    property bool playing: false

    highlighted: current
    enabled: modelData.playable
    text: modelData.title
    Accessible.description: modelData.artist

    contentItem: RowLayout {
        spacing: Kirigami.Units.largeSpacing

        Item {
            Layout.preferredWidth: Kirigami.Units.gridUnit * 1.5
            Layout.preferredHeight: Kirigami.Units.iconSizes.small

            PlasmaComponents3.Label {
                anchors.centerIn: parent
                visible: !row.current && !row.hovered
                text: row.index + 1
                opacity: 0.6
                font: Kirigami.Theme.smallFont
            }

            Kirigami.Icon {
                anchors.centerIn: parent
                width: Kirigami.Units.iconSizes.small
                height: Kirigami.Units.iconSizes.small
                visible: row.current || row.hovered
                source: row.playing ? "media-playback-playing"
                    : row.current && !row.hovered ? "media-playback-paused" : "media-playback-start"
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                text: row.modelData.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.bold: row.current
            }

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                text: row.modelData.artist
                textFormat: Text.PlainText
                elide: Text.ElideRight
                opacity: 0.7
                font: Kirigami.Theme.smallFont
            }
        }

        PlasmaComponents3.Label {
            text: KCoreAddons.Format.formatDuration(row.modelData.duration, KCoreAddons.FormatTypes.FoldHours)
            opacity: 0.7
            font: Kirigami.Theme.smallFont
        }
    }
}
