{ lib, fetchurl, antigravity-hub }:

#-- Google Antigravity (the "hub" desktop app, not the antigravity-ide VS Code
#-- fork): https://antigravity.google/download
#--
#-- nixpkgs packages it already (pkgs/by-name/an/antigravity-hub), but lags
#-- upstream's release feed. This reuses that derivation — its dependency
#-- list, ANGLE runpath fix, desktop entry and Wayland wrapper — and only
#-- swaps in the tarball pinned in manifest.json. Refresh the pin with
#-- ./update.sh (run by nxmanifest), then rebuild.
#--
#-- Once the channel's own antigravity-hub reaches the pinned version, the
#-- stock package is used as-is, so a stale pin never downgrades it.
let
    manifest = lib.importJSON ./manifest.json;
    baseUrl = "https://storage.googleapis.com/antigravity-public/antigravity-hub";

    ## 2.42.0 renamed the Electron binary antigravity → antigravity-app and
    ## set package.json `desktopName` to antigravity-app.desktop, which makes
    ## the Wayland app_id `antigravity-app`. nixpkgs (2.38.0 as of 2026-12-21)
    ## still wraps the old binary name, and its launcher's StartupWMClass is
    ## `antigravity`, so Plasma/Krema would no longer tie the window to it.
    ## The launcher keeps its name (antigravity-hub.desktop is pinned in
    ## Krema); only StartupWMClass follows the new app_id. Gated on the
    ## version so a rollback to 2.41.x still builds.
    appBinary = lib.versionAtLeast manifest.version "2.42.0";
in
if lib.versionAtLeast antigravity-hub.version manifest.version then
    antigravity-hub
else
    antigravity-hub.overrideAttrs (old: {
        inherit (manifest) version;

        ## Download paths embed a build ID beside the version.
        src = fetchurl {
            url = "${baseUrl}/${manifest.version}-${manifest.buildId}/linux-x64/Antigravity.tar.gz";
            inherit (manifest) sha256;
        };

        postFixup =
            if appBinary then
                builtins.replaceStrings
                    [ "$out/share/antigravity/antigravity " ]
                    [ "$out/share/antigravity/antigravity-app " ]
                    old.postFixup
                + ''
                    desktop=$out/share/applications/antigravity-hub.desktop
                    if [ -f "$desktop" ]; then
                        sed -i 's/^StartupWMClass=.*/StartupWMClass=antigravity-app/' "$desktop"
                    fi
                ''
            else
                old.postFixup;

        passthru = old.passthru // {
            inherit (manifest) buildId;
            updateScript = ./update.sh;
        };
    })

# <> #
