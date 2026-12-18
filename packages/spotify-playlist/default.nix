{ lib, stdenvNoCC }:

stdenvNoCC.mkDerivation {
    pname = "spotify-playlist";
    version = "0.1.0";

    # Local workshop project — a desktop widget listing one Spotify playlist,
    # with playback controls for the Spotify app over MPRIS. QML only, no
    # compilation; tests/ stays in the workshop.
    src = ../../workshop/spotify-playlist/package;

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
        runHook preInstall
        mkdir -p "$out/share/plasma/plasmoids/org.jdmlabs.spotifyplaylist"
        cp -r . "$out/share/plasma/plasmoids/org.jdmlabs.spotifyplaylist/"
        runHook postInstall
    '';

    meta = {
        description = "Plasma widget listing a Spotify playlist, with playback controls for the Spotify app";
        license = lib.licenses.gpl2Plus;
        platforms = lib.platforms.linux;
    };
}

# <> #
