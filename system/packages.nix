{ pkgs, lib, ... }:

let
    # --- Custom Package Definitions ---
    customPkgs = {
        # Google Antigravity desktop app (2026-12-07): nixpkgs' antigravity-hub
        # on the manifest's newer tarball; stock once nixpkgs catches up.
        antigravity    = pkgs.callPackage ../packages/antigravity-hub {};
        # Breeze NG style + decoration + global themes (2026-12-12), from
        # upstream's `ng` branch; `{ withLaunch = true; }` adds NG Launch.
        breeze-ng      = pkgs.kdePackages.callPackage ../packages/breeze-ng {};
        clate          = pkgs.callPackage ../packages/clate {};
        claude-code    = pkgs.callPackage ../packages/claude-code {};
        claude-desktop = pkgs.callPackage ../packages/claude-desktop {};
        gh-clone       = pkgs.callPackage ../packages/gh-clone {};
        jopdf          = pkgs.callPackage ../packages/jopdf {};
        kde-darkly     = pkgs.callPackage ../packages/kde-darkly {};
        #kde-klassy     = pkgs.callPackage ../packages/kde-klassy {};
        #kde-vinyl      = pkgs.callPackage ../packages/kde-vinyl {};
        krema          = pkgs.kdePackages.callPackage ../packages/krema {};
        marktext       = pkgs.callPackage ../packages/marktext {};
        nyxt-custom    = pkgs.callPackage ../packages/nyxt-custom { };
        # Proton's AI assistant (2026-12-16): updater and crash reporting off,
        # mail reading asks first; needs protonmail-bridge-gui for mail.
        proton-lumo    = pkgs.callPackage ../packages/proton-lumo {};
        #sddm-persev    = pkgs.callPackage ../packages/sddm-perseverance {};
        stage-manager  = pkgs.callPackage ../packages/stage-manager {};
        standardnotes  = pkgs.callPackage ../packages/standardnotes {};
        strawberry     = pkgs.callPackage ../packages/strawberry-master {};
        symbolic-cal   = pkgs.callPackage ../packages/symbolic-calendar {};
        system-panel   = pkgs.callPackage ../packages/system-panel {};
        vivaldi        = pkgs.callPackage ../packages/vivaldi-snapshot {
            # Custom package: nothing wires NIXOS_OZONE_WL in, so force ozone
            # Wayland here or Vivaldi silently runs on XWayland.
            commandLineArgs = "--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations";
        };
        wavebox        = pkgs.callPackage ../packages/wavebox-beta {};
        # nixpkgs WezTerm + the cell border protocol patch (2026-11-20); falls
        # back to stock WezTerm, with a warning, when nixpkgs bumps it.
        wezterm        = pkgs.callPackage ../packages/wezterm {};
    };

    # --- System Python ---
    # One declared interpreter for shebangs, one-liners, Claude Code sessions
    # and PhpStorm's Python Portable plugin (exposed at /etc/jetbrains/python
    # below).
    #
    # The doc override is temporary (2026-12-25): Python 3.14.11's conf.py names
    # its search scorer relative to Doc/, but nixpkgs runs sphinx one level up
    # (nixpkgs#607229). Go back to the bare env once that is fixed.
    systemPython = let
        env = pkgs.python3.withPackages (p: [ p.cryptography p.pip ]);
    in env // {
        doc = env.doc.overrideAttrs {
            preBuildSphinx = "[ -e tools ] || ln -s Doc/tools tools";
        };
    };

    # --- Package Categories ---
    pkgsByCategories = {
        nixos = with pkgs; [
            fastfetch
            nixos-icons
            nix-prefetch-github
        ];

        system-tools = with pkgs; [
            bc
            btrfs-progs
            coreutils-full
            curl
            diffutils
            dmidecode
            dnsutils
            dysk
            file
            htop
            inetutils
            inxi
            jq
            killall
            lm_sensors
            lsd
            lshw
            nvme-cli
            pciutils
            smartmontools
            stressapptest
            systemctl-tui
            usbutils
            wget
        ];

        graphics-multimedia = with pkgs; [
            # Multimedia support.
            gst_all_1.gstreamer
            gst_all_1.gst-plugins-base
            gst_all_1.gst-plugins-good

            audacity_3
            #audacity
            cuetools
            easytag
            ffmpeg-full
            figma-linux
            flacon
            # Flacon's encoders/decoders. Its wrapper has them on PATH, but Flacon saves absolute paths in
            # ~/.config/flacon/flacon.conf (/run/current-system/sw/bin/…) and never looks past a saved one.
            flac
            lame
            monkeys-audio
            opus-tools
            sox
            ttaenc
            wavpack
            imagemagick
            inkscape
            # uosc commented out 2026-12-17: its control bar puts subtitles behind a track menu, where the
            # stock OSC cycles them on click. Right-click pause is ~/.config/mpv/input.conf (mpv 0.42 default).
            (mpv.override { scripts = with mpvScripts; [ sponsorblock /* uosc */ ]; })
            nomacs
            nvtop
            pavucontrol
            realesrgan-ncnn-vulkan # Vulkan upscaler (`enlarge` shell function)
            shotcut
            vorbis-tools
            vulkan-tools
            wayland-utils

            # MKVToolNix
            mkvtoolnix
        ];

        development = with pkgs; [
            # Base Toolchain
            circleci-cli # read build logs and pipelines for the Origin sites
            ddev
            gcc
            gh
            git
            gnumake
            mkcert
            ninja
            nodejs
            pkg-config
            terminus # Pantheon CLI for the Origin deploy.sh; came with packages/deck until 2026-12-24
            yarn

            # Python — the declared env from the let block above
            systemPython

            # GNOME/GTK Development
            glib-networking

            # IDEs & Tools
            phpstorm
            sublime4-dev

            # PHP Quality Tools
            php83
            phpPackages.php-codesniffer
            phpPackages.php-cs-fixer
            phpstan

            # Android
            android-tools
        ];

        kde-plasma-core = with pkgs.kdePackages; [
            extra-cmake-modules

            # Core Shell & Workspaces
            layer-shell-qt
            plasma-desktop
            plasma-wayland-protocols
            plasma-workspace
            plasma5support

            # System Integration
            baloo
            baloo-widgets
            bluedevil
            drkonqi
            kde-cli-tools
            koko
            kwallet
            kwallet-pam
            kwayland
            kwindowsystem
            modemmanager-qt
            networkmanager-qt

            # Theming & Assets
            breeze
            breeze-icons
            ksvg

            # Qt 6 Base
            qtbase
            qtdeclarative
            qtsvg
            qttools
            qtwebengine
        ];

        kde-applications = with pkgs.kdePackages; [
            ark
            dolphin
            dolphin-plugins
            filelight
            ffmpegthumbs
            kate
            kcalc
            kdbusaddons
            kdegraphics-thumbnailers
            kdesdk-thumbnailers
            ksshaskpass
            okular
            partitionmanager
        ];

        gnome-stack = with pkgs; [
            adwaita-icon-theme
            gcolor3
            nautilus
        ];

        network-web = with pkgs; [
            filezilla
            firefox-nightly
            google-chrome
            microsoft-edge
            mullvad-browser
            proton-vpn
            protonmail-bridge-gui
            tor-browser
        ];

        office = with pkgs; [
            libreoffice-qt-stable
        ];

        utilities = with pkgs; [
            fuzzel
            hyprpicker
            libnotify
            p7zip-rar
            pandoc
            python3Packages.weasyprint
            rar
            unrar
            unzip
            wl-clipboard
        ];

        theming-compat = with pkgs; [
            comixcursors
        ];

        custom = (builtins.attrValues customPkgs);
    };
in {
    imports = [
        ../packages/claude-code-browser
        ../packages/gps-signature
        ../packages/gimp
    ];

    # KDE exclude list.
    environment.plasma6.excludePackages = with pkgs.kdePackages; [
        discover
        elisa
        itinerary
        khelpcenter
        krdp
        plasma-browser-integration
        #plasma-workspace-wallpapers
    ];

    # GNOME exclude list.
    environment.gnome.excludePackages = with pkgs; [
        decibels
        geary
        gnome-calculator
        gnome-calendar
        gnome-console
        gnome-contacts
        gnome-maps
        gnome-music
        gnome-tour
        gnome-weather
    ];

    # Flatten the attribute set of lists into a single list.
    environment.systemPackages = lib.flatten (builtins.attrValues pkgsByCategories);

    # PhpStorm's Python Portable plugin takes an interpreter *folder*
    # (anything with bin/python3) and stores that path, so hand it a
    # symlink that follows rebuilds instead of a raw /nix/store path.
    # Settings ▸ Python Portable ▸ Add from Disk… → /etc/jetbrains/python
    environment.etc."jetbrains/python".source = systemPython;
}

# <> #
