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

        passthru = old.passthru // {
            inherit (manifest) buildId;
            updateScript = ./update.sh;
        };
    })

# <> #
