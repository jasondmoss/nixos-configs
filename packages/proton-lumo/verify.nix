## Post-refresh build check for nxmanifest (same contract as packages/krema):
## nxmanifest builds this after a version change and reverts manifest.json if
## it fails. update.sh also builds its `cargoDeps` and `npmDeps` attributes to
## learn their hashes.
let
    pkgs = import <nixpkgs> { config.allowUnfree = true; };
in
    pkgs.callPackage ./. { }

# <> #
