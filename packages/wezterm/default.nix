{ lib, wezterm }:

#-- WezTerm + the cell border protocol (draft, version 1).
#--
#-- Cell borders are thin lines on the edges and centrelines of cells that do
#-- not use up a character position; a border is a cell attribute like a
#-- background colour, so it scrolls, erases and reflows with the text:
#--     https://www.joshka.net/cell-borders/
#--     https://github.com/joshka/ghostty/blob/joshka/cell-borders/specs/cell-border-protocol.md
#--
#-- Upstream WezTerm has no implementation (the reference one is a Ghostty
#-- fork), so cell-borders.patch is a local port, written 2026-11-20 against
#-- the nixpkgs pin 458a100c (0-unstable-2026-11-08), rebased 2026-11-29
#-- onto ee6f3044 (0-unstable-2026-11-20) and re-targeted unchanged 2026-12-13
#-- to b65608c3 (0-unstable-2026-11-29; upstream touched none of its files)
#-- and 2026-12-15 to 01821526 (0-unstable-2026-12-10; of its files, upstream
#-- touched only term/src/test/mod.rs, and the patch applied without fuzz)
#-- and 2026-12-25 to d3ea91de (0-unstable-2026-12-21; upstream touched none
#-- of its files):
#--   wezterm-cell           border.rs — BorderSet / BorderStroke and the
#--                          payload parser; the set rides in CellAttributes
#--                          (FatAttributes.border), so the pen carries it into
#--                          every printed and erased cell with no other change
#--   wezterm-escape-parser  `DCS 1 + b` is collected as a ShortDeviceControl
#--   term                   terminalstate/border.rs — pen, pen-clear, set,
#--                          clear and the capability query
#--   wezterm-gui            render/cell_border.rs — layout into pixel
#--                          rectangles (shared-edge merge, box-drawing style
#--                          joins) painted after the lines of each pane
#--
#-- Reports `pen,rect,half,center,palette,style,priority`. Not implemented:
#-- rounded joints (`round`, `outside`, `radius`) — those commands are ignored
#-- and the features are not reported, so applications draw square corners.
#-- Known gaps: a rectangle command cannot give the two halves of a wide
#-- character different borders, and a block cursor is drawn under below-text
#-- borders rather than over them.
#--
#-- The patch carries its own tests (wezterm-cell, wezterm-term, wezterm-gui);
#-- they run in checkPhase. `wezterm-cell-borders-demo` draws a test card.
#--
#-- The mux wire format gains a field, so a patched client cannot talk to an
#-- unpatched wezterm-mux-server (ssh/unix domains to other machines).
#--
#-- Channel bumps: the patch is only applied to the WezTerm it was written
#-- for (`patchedVersion`). When nixpkgs moves wezterm, this falls back to the
#-- stock package with an evaluation warning instead of failing an unattended
#-- `nxup` in patchPhase. To follow the bump: check that the patch still
#-- applies (`nix-build -E '(import <nixpkgs/nixos> {}).pkgs.callPackage ./. {}'`
#-- after changing `patchedVersion`), rebase it if not.
let
    patchedVersion = "0-unstable-2026-12-21";
in
if wezterm.version != patchedVersion then
    lib.warn
        "packages/wezterm: cell-borders.patch targets ${patchedVersion}, nixpkgs has ${wezterm.version}; using stock WezTerm without cell borders"
        wezterm
else
    wezterm.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./cell-borders.patch ];

        postInstall = (old.postInstall or "") + ''
            install -Dm755 ${./cell-borders-demo.sh} $out/bin/wezterm-cell-borders-demo
        '';
    })

# <> #
