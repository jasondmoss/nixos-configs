{ pkgs, ... }:

#-- ClaudeCodeBrowser — Firefox browser automation for Claude Code.
#--
#-- Components installed:
#--   claudecodebrowser-host   — native messaging host (launched by Firefox)
#--   claudecodebrowser-mcp    — MCP stdio wrapper (register with Claude Code)
#--   claudecodebrowser-server — MCP HTTP/WS server (auto-started; manual run for debugging)
#--   claudecodebrowser-agent  — standalone CLI automation agent
#--
#-- Runtime state lives in ~/.claudecodebrowser (logs, api_token) and
#-- screenshots in /tmp/claudecodebrowser/screenshots.

let
    pythonEnv = pkgs.python3.withPackages (ps: [ ps.websockets ]);

    #-- Launcher for the dedicated "Claude" Firefox profile — the only
    #-- profile with the ClaudeCodeBrowser extension installed. It is an
    #-- in-app profile-groups profile (not in profiles.ini), so it must be
    #-- launched by path, not with -P. The directory is registered in the
    #-- group DB (~/.mozilla/firefox/Profile Groups/62c9e87a.sqlite).
    firefoxClaudeProfileDir = "/home/me/.mozilla/firefox/profile-claude";

    firefoxClaudeDesktopItem = pkgs.makeDesktopItem {
        type = "Application";
        terminal = false;
        name = "firefox-claude";
        desktopName = "Firefox (Claude Code)";
        exec = "firefox-nightly --profile \"${firefoxClaudeProfileDir}\" %u";
        # Theme icon name, not a file path — Krema cannot render absolute Icon=
        # paths (see packages/firefox-nightly). SVG in ~/.icons/hicolor/scalable/apps.
        icon = "custom-firefox-claude";
        startupWMClass = "firefox-claude";
        categories = [ "Network" "WebBrowser" ];
    };

    #-- Commit + hash come from manifest.json. This package is deliberately
    #-- NOT part of the nxmanifest auto-update sweep: its updater is named
    #-- repin.sh rather than update.sh, and nxmanifest only picks up
    #-- directories holding both manifest.json and update.sh. Upstream
    #-- publishes no tags, so automatic updating would mean tracking main and
    #-- silently discarding the source review noted above. Re-pin by hand with
    #-- ./repin.sh <rev> after reading the diff.
    manifest = pkgs.lib.importJSON ./manifest.json;

    claudecodebrowser = pkgs.stdenv.mkDerivation {
        pname = "claudecodebrowser";

        inherit (manifest) version;

        src = pkgs.fetchFromGitHub {
            owner = "nanogenomic";
            repo = "ClaudeCodeBrowser";
            inherit (manifest) rev hash;
        };

        #-- Local patch (2026-12-02). It is a unified diff, so a re-pin that
        #-- moves this code fails the build instead of silently dropping the
        #-- fixes.
        patches = [ ./patches/local-queue-and-logging.patch ];

        nativeBuildInputs = [ pkgs.makeWrapper ];

        dontBuild = true;

        installPhase = ''
mkdir -p $out/bin $out/share/claudecodebrowser $out/lib/mozilla/native-messaging-hosts

#-- Keep the repo layout: the native host locates server.py relative to itself.
cp -r native-host mcp-server agent $out/share/claudecodebrowser/

#-- lsof is used by the native host to reap stale server processes.
makeWrapper ${pythonEnv}/bin/python3 $out/bin/claudecodebrowser-host \
 --add-flags "$out/share/claudecodebrowser/native-host/claudecodebrowser_host.py" \
 --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.lsof ]}

makeWrapper ${pythonEnv}/bin/python3 $out/bin/claudecodebrowser-mcp \
 --add-flags "$out/share/claudecodebrowser/mcp-server/stdio_wrapper.py"

makeWrapper ${pythonEnv}/bin/python3 $out/bin/claudecodebrowser-server \
 --add-flags "$out/share/claudecodebrowser/mcp-server/server.py" \
 --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.lsof ]}

makeWrapper ${pythonEnv}/bin/python3 $out/bin/claudecodebrowser-agent \
 --add-flags "$out/share/claudecodebrowser/agent/browser_agent.py"

#-- Native messaging manifest pointing at the store path of the host.
cat > $out/lib/mozilla/native-messaging-hosts/claudecodebrowser.json << EOF
{
  "name": "claudecodebrowser",
  "description": "ClaudeCodeBrowser Native Messaging Host - Bridge between Firefox extension and MCP server",
  "path": "$out/bin/claudecodebrowser-host",
  "type": "stdio",
  "allowed_extensions": [
    "claudecodebrowser@ligandal.com"
  ]
}
EOF
        '';

        meta = with pkgs.lib; {
            description = "Firefox browser automation MCP server for Claude Code";
            homepage = "https://github.com/nanogenomic/ClaudeCodeBrowser";
            license = licenses.mit;
            platforms = platforms.linux;
        };
    };
in {
    environment.systemPackages = [
        claudecodebrowser

        #-- Create desktop entry.
        firefoxClaudeDesktopItem
    ];

    #-- Firefox always scans ~/.mozilla/native-messaging-hosts, regardless of
    #-- how it was packaged; symlink the manifest there declaratively.
    systemd.user.tmpfiles.rules = [
        "L+ %h/.mozilla/native-messaging-hosts/claudecodebrowser.json - - - - ${claudecodebrowser}/lib/mozilla/native-messaging-hosts/claudecodebrowser.json"
    ];
}

# <> #
