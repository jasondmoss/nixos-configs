{ megasync }:

#-- MEGAsync with its monochrome tray icons.
#--
#-- MEGAsync 6.7 draws every tray state from one of three icon sets: dark/
#-- (white glyphs) and light/ (black glyphs), picked from the panel's colour
#-- scheme, and reddish/ (the red disc), which TrayIconManager::themePrefix()
#-- hard-codes for Linux. The states are badges on the MEGA disc (paused,
#-- offline, blocked/warning) and frame animations (a sync ring while
#-- transferring, logging in, promotions).
#--
#-- Here Linux gets dark/ instead. The panel-contrast module lists MEGAsync in
#-- Panel Colorizer's `maskTrayItems`, which redraws the icon in the panel's
#-- text colour from its alpha channel: the white set keeps the M as a hole
#-- and the dimmed disc of the paused/offline states, where the opaque red
#-- disc came out as a plain blob. So the icon follows the wallpaper and still
#-- shows what MEGAsync is doing.
#--
#-- Guarded on the source rather than the version, so it keeps applying across
#-- nixpkgs bumps while the line is there; when upstream changes it the build
#-- prints a warning and MEGAsync keeps its own choice (masked red disc).
megasync.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
        if grep -q 'QStringLiteral(":/reddish/")' src/MEGASync/gui/TrayIconManager.cpp; then
            substituteInPlace src/MEGASync/gui/TrayIconManager.cpp \
                --replace-fail 'QStringLiteral(":/reddish/")' 'QStringLiteral(":/dark/")'
        else
            echo "packages/megasync: warning: :/reddish/ not found in TrayIconManager.cpp, tray icons left as upstream" >&2
        fi
    '';
})

# <> #
