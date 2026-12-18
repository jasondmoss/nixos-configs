/*
    KWin script the Spotify Playlist widget runs over KWin's scripting D-Bus API
    ("Show Spotify"). A KWin window rule keeps Spotify minimized and off the
    taskbar, pager and Alt+Tab, and on Wayland KWin ignores Spotify's own MPRIS
    Raise (a client can't activate itself), so KWin brings the window up.

    SPDX-License-Identifier: GPL-2.0-or-later
*/
for (const w of workspace.windowList()) {
    if (w.resourceClass === "spotify" && w.normalWindow) {
        w.minimized = false;
        workspace.activeWindow = w;
        break;
    }
}
