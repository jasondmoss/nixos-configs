## Post-refresh build check for nxmanifest: a new release is accepted only if
## it still autoPatchelfs against the dependency list of nixpkgs'
## antigravity-hub. Same callPackage as system/packages.nix, so the rebuild
## reuses this output.
let
    pkgs = import <nixpkgs> { config.allowUnfree = true; };
in
pkgs.callPackage ./. { }

# <> #
