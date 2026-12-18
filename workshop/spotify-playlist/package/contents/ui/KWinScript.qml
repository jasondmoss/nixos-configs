/*
    Runs a script from contents/code in KWin over its scripting D-Bus API:
    unload any earlier copy, load, run, and unload again shortly after (KWin
    reads and starts the script asynchronously).

    SPDX-License-Identifier: GPL-2.0-or-later
*/
import QtQuick
import org.kde.plasma.workspace.dbus as DBus

Item {
    id: runner

    property string _loadedName: ""

    function _call(objectPath: string, iface: string, member: string, signature: string, args: var): var {
        return new Promise((resolve, reject) => {
            DBus.SessionBus.asyncCall({
                "service": "org.kde.KWin",
                "path": objectPath,
                "iface": iface,
                "member": member,
                "signature": signature,
                "arguments": args,
            }, resolve, reject);
        });
    }

    function _unload(name: string): var {
        return _call("/Scripting", "org.kde.kwin.Scripting", "unloadScript", "(s)", [new DBus.string(name)]);
    }

    // Resolves to true once KWin has started the script.
    function run(fileName: string): var {
        const path = decodeURIComponent(Qt.resolvedUrl("../code/" + fileName).toString().replace(/^file:\/\//, ""));
        const name = "org.jdmlabs.spotifyplaylist." + fileName;
        return _unload(name)
            .then(() => _call("/Scripting", "org.kde.kwin.Scripting", "loadScript", "(ss)",
                              [new DBus.string(path), new DBus.string(name)]))
            .then(reply => {
                if (reply.value < 0) {
                    throw new Error("KWin refused to load " + path);
                }
                return _call("/Scripting/Script" + reply.value, "org.kde.kwin.Script", "run", "", []);
            })
            .then(() => {
                runner._loadedName = name;
                unloadLater.restart();
                return true;
            })
            .catch(e => {
                console.warn("spotifyplaylist: KWin script", fileName, "failed:", e && e.error ? e.error.message : e);
                return false;
            });
    }

    Timer {
        id: unloadLater
        interval: 2000
        onTriggered: runner._unload(runner._loadedName).catch(() => {})
    }
}
