/*
    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

import "../code/playlist.js" as Playlist

KCM.SimpleKCM {
    id: page

    property alias cfg_playlistUrl: urlField.text
    property alias cfg_refreshHours: refreshSpin.value
    property alias cfg_keepInPlaylist: keepBox.checked

    Kirigami.FormLayout {
        QQC2.TextField {
            id: urlField
            Kirigami.FormData.label: i18n("Playlist:")
            Layout.preferredWidth: Kirigami.Units.gridUnit * 22
            placeholderText: "https://open.spotify.com/playlist/…"
        }

        QQC2.Label {
            Layout.preferredWidth: urlField.Layout.preferredWidth
            visible: urlField.text !== "" && Playlist.playlistId(urlField.text) === ""
            text: i18n("Not a playlist link. In Spotify use Share → Copy link to playlist.")
            color: Kirigami.Theme.negativeTextColor
            wrapMode: Text.Wrap
        }

        QQC2.SpinBox {
            id: refreshSpin
            Kirigami.FormData.label: i18n("Reload track list every:")
            from: 1
            to: 168
            textFromValue: (value, locale) => i18np("%1 hour", "%1 hours", value)
            valueFromText: (text, locale) => parseInt(text) || 1
        }

        QQC2.CheckBox {
            id: keepBox
            Kirigami.FormData.label: i18n("Playback:")
            text: i18n("Stay in this playlist after a track played from here ends")
        }

        QQC2.Label {
            Layout.preferredWidth: urlField.Layout.preferredWidth
            text: i18n("Spotify Free can't start a playlist at a chosen track, so the widget opens each track "
                + "itself and moves on to the next one when it ends. Skipping or choosing other music in the "
                + "Spotify app ends that.")
            wrapMode: Text.Wrap
            font: Kirigami.Theme.smallFont
            opacity: 0.7
        }
    }
}
