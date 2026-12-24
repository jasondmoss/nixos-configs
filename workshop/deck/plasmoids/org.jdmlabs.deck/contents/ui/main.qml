/*
    Deck — the Git and Gulp cards side by side in one widget. The cards are
    the shared components in ../../../common; only the Git card reports
    PhpStorm's windows to the agent (one tracker is enough).

    SPDX-License-Identifier: GPL-2.0-or-later
*/
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.DefaultBackground | PlasmaCore.Types.ConfigurableBackground
    toolTipMainText: i18n("Deck")

    fullRepresentation: RowLayout {
        Layout.minimumWidth: Kirigami.Units.gridUnit * 36
        Layout.minimumHeight: Kirigami.Units.gridUnit * 10
        Layout.preferredWidth: Kirigami.Units.gridUnit * 58
        Layout.preferredHeight: Kirigami.Units.gridUnit * 19

        spacing: Kirigami.Units.largeSpacing

        GitCard {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            port: Plasmoid.configuration.port
            interval: Plasmoid.configuration.gitInterval
            trackPhpStorm: Plasmoid.configuration.trackPhpStorm
            showUntracked: Plasmoid.configuration.showUntracked
            showPath: Plasmoid.configuration.showPath
            idleWhenNoProject: Plasmoid.configuration.idleWhenNoProject
        }

        Kirigami.Separator {
            Layout.fillHeight: true
            Layout.topMargin: Kirigami.Units.smallSpacing
            Layout.bottomMargin: Kirigami.Units.smallSpacing
        }

        GulpCard {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.preferredWidth: 1
            port: Plasmoid.configuration.port
            trackPhpStorm: false
            fontSize: Plasmoid.configuration.fontSize
            wrapLines: Plasmoid.configuration.wrapLines
            maxLines: Plasmoid.configuration.maxLines
            idleWhenNoProject: Plasmoid.configuration.idleWhenNoProject
        }
    }
}
