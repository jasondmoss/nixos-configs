{ config, lib, pkgs, ... }:

#-- deck — desktop cards for the project open in PhpStorm.
#--
#-- After Alexander Shumenko's "Deck" for macOS (glance-able cards on the
#-- desktop instead of forty browser tabs), as plain Plasma widgets. Two
#-- cards — Git and Gulp (workshop/deck/plasmoids) — poll one user service,
#-- deck-agent (workshop/deck/agent), over HTTP on 127.0.0.1.
#--
#-- The cards read the active PhpStorm window's caption through
#-- Plasma's TasksModel ("Title [~/path] – file") and post the project to the
#-- agent, which then tracks that repository and runs `gulp default` with the
#-- project's own node_modules/gulp — the same command as PhpStorm's gulp run
#-- configuration, so the floating Run window is no longer needed — or, for
#-- themes without a gulpfile, the theme's `npm run watch`. Both go quiet
#-- while PhpStorm has no project open.
#--
#-- The CircleCI and Pantheon cards were removed 2026-12-24 (unused); their
#-- source is in git history, last present in ff86de2.
#--
#-- Runtime overrides go in ~/.config/deck/config.json; `deck-agent
#-- --print-config` shows the merge. One-time setup after the switch: add the
#-- "Deck" widget (or the two "Deck: …" ones) to the desktop, Development
#-- Tools category. `journalctl --user -u deck-agent -f` follows the agent;
#-- `curl -s localhost:47657/state | jq` dumps everything the cards see.

with lib;

let
    cfg = config.services.deck;

    configFile = pkgs.writeText "deck-config.json" (builtins.toJSON cfg.settings);
in {
    options.services.deck = {
        enable = mkOption {
            type = types.bool;
            default = true;
            description = "Install the Deck cards and run the deck-agent user service.";
        };

        agent = mkOption {
            type = types.package;
            default = pkgs.callPackage ./package.nix { };
            defaultText = literalExpression "pkgs.callPackage ./package.nix { }";
            description = "The deck-agent service.";
        };

        plasmoids = mkOption {
            type = types.package;
            default = pkgs.callPackage ./plasmoids.nix { };
            defaultText = literalExpression "pkgs.callPackage ./plasmoids.nix { }";
            description = "The Deck plasmoids.";
        };

        settings = mkOption {
            type = (pkgs.formats.json { }).type;
            default = {
                port = 47657;
                gulp = {
                    task = "default";     # when the theme has a gulpfile …
                    # … otherwise the first of these package.json scripts (webpack themes)
                    npm_scripts = [ "watch" "dev" "develop" "start" ];
                    auto_start = true;    # start the watcher when a project becomes active
                    stop_others = false;  # keep other projects' watchers running
                };
            };
            description = ''
                Agent configuration, merged over the defaults in deck-agent.py;
                ~/.config/deck/config.json is merged on top at runtime.
            '';
        };
    };

    config = mkIf cfg.enable {
        environment.systemPackages = [
            cfg.agent
            cfg.plasmoids
        ];

        systemd.user.services.deck-agent = {
            description = "Deck agent — data hub for the Deck Plasma cards";
            wantedBy = [ "plasma-workspace.target" ];
            after = [ "plasma-plasmashell.service" ];
            partOf = [ "graphical-session.target" ];

            environment.DECK_CONFIG = configFile;

            serviceConfig = {
                ExecStart = getExe cfg.agent;
                # Stopping the service stops the gulp watchers with it.
                KillMode = "control-group";
                Restart = "on-failure";
                RestartSec = 3;
            };
        };
    };
}

# <> #
