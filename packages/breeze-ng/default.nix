{
    lib, stdenv, fetchFromGitHub, cmake, extra-cmake-modules, python3, wrapQtAppsHook,
    qtbase, qtdeclarative, qtsvg, qtwayland, frameworkintegration, kcmutils, kcolorscheme,
    kconfig, kcoreaddons, kdecoration, kguiaddons, ki18n, kiconthemes, kirigami,
    kwindowsystem, layer-shell-qt, libplasma, plasma-wayland-protocols, wayland,
    wayland-scanner,

    ## NG Launch (ng/launch): a pre-screen in place of the bouncing launch
    ## cursor, started from /etc/xdg/autostart in *every* Plasma session,
    ## whatever style is in use. Upstream's Fedora/Debian packages include it,
    ## its own installer treats it as a separate part; off here, so installing
    ## the package changes nothing until a Breeze NG theme is chosen.
    withLaunch ? false,
}:

let
    ## Tracks upstream's `ng` branch (its default; there is no master), pinned
    ## to a commit. Everything in manifest.json comes from ./update.sh (run by
    ## nxmanifest before every nxup): the commit, its date, its
    ## fetchFromGitHub hash and the `<date>.<rev>` version.
    manifest = lib.importJSON ./manifest.json;

    ## Files the main CMake project still installs under stock Breeze's names
    ## (its colour schemes, QtCurve preset, `breeze_*` translation domains,
    ## CMake config). system-path links all of /lib and /share with
    ## ignoreCollisions, so they would silently shadow kdePackages.breeze or be
    ## shadowed by it. Upstream's packages install the whole project under
    ## /opt/ng/breeze-ng for the same reason; here they go to $out/opt/breeze-ng,
    ## out of every search path.
    privatePaths = [ "lib/cmake" "share/QtCurve" "share/color-schemes" "share/locale" ];

    ## Everything else $out may hold. postInstall fails the build on any other
    ## file, so a new upstream file under a stock Breeze name stops at
    ## verify.nix (nxmanifest then keeps the old pin) instead of reaching the
    ## system profile.
    exposed = lib.concatStringsSep "|" ([
        "bin/breezeng-settings"
        "lib/qt-6/plugins/(styles/breezeng6|kstyle_config/breezengstyleconfig)\\.so"
        "lib/qt-6/plugins/org\\.kde\\.kdecoration3(\\.kcm)?/(org\\.kde\\.breezeng|kcm_breezengdecoration)\\.so"
        "lib/breeze-ng-(kirigami|qml)/.*"
        "share/applications/(breezengstyleconfig|kcm_breezengdecoration)\\.desktop"
        "share/color-schemes/BreezeNG[A-Za-z]*\\.colors"
        "share/kstyle/themes/breezeng\\.themerc"
        "share/plasma/desktoptheme/breeze-ng-(soft|glass|aurora)/.*"
        "share/plasma/look-and-feel/org\\.morzilla\\.breezeng\\.[a-z.]+/.*"
        "etc/xdg/plasma-workspace/env/breeze-ng-kirigami\\.sh"
        "share/doc/breeze-ng/.*"
    ] ++ lib.optionals withLaunch [
        "bin/ng-launch"
        "share/applications/ng-launch\\.desktop"
        "etc/xdg/autostart/ng-launch\\.desktop"
        "share/kwin/(scripts/nglaunch|effects/nglauncheffect)/.*"
    ]);
in
stdenv.mkDerivation {
    pname = "breeze-ng";
    inherit (manifest) version;

    src = fetchFromGitHub {
        owner = "Morzilla";
        repo = "breeze-ng";
        inherit (manifest) rev hash;
    };

    ## The Plasma styles are generated from Plasma's default one, which the
    ## script expects at the FHS path.
    postPatch = ''
        substituteInPlace ng/plasma-style/make-plasma-style.py \
            --replace-fail "'/usr/share/plasma/desktoptheme/default'" \
                           "'${libplasma}/share/plasma/desktoptheme/default'"
    '';

    nativeBuildInputs = [
        cmake
        extra-cmake-modules
        python3
        wrapQtAppsHook
    ] ++ lib.optionals withLaunch [
        wayland-scanner
    ];

    buildInputs = [
        qtbase
        qtdeclarative
        qtsvg
        frameworkintegration
        kcmutils
        kcolorscheme
        kconfig
        kcoreaddons
        kdecoration
        kguiaddons
        ki18n
        kiconthemes
        kirigami
        kwindowsystem
    ] ++ lib.optionals withLaunch [
        layer-shell-qt
        plasma-wayland-protocols
        qtwayland
        wayland
    ];

    ## As upstream's own packages (packaging/breeze-ng.spec): Qt 6 only, no
    ## cursors or wallpapers (stock Breeze ships the same ones).
    cmakeFlags = [
        "-DBUILD_QT5=OFF"
        "-DBUILD_TESTING=OFF"
        "-DBUILD_CURSOR=OFF"
        "-DWITH_WALLPAPERS=OFF"
    ];

    ## Two more CMake projects inside the source, as in the spec:
    ##  ng/kirigami-platform — Aurora for Kirigami apps: a stand-in for
    ##    qqc2-desktop-style's platform plugin, *same file name*
    ##    (org.kde.desktop.so), so it lives in a directory of its own that the
    ##    env script below puts first in QT_PLUGIN_PATH. Also installs the
    ##    org.kde.breezeng Qt Quick Controls style (lib/breeze-ng-qml).
    ##  ng/launch — NG Launch, only with withLaunch.
    postInstall = ''
        subproject() {
            local name="$1"; shift
            cmake -S "../ng/$name" -B "$name-build" \
                -DCMAKE_BUILD_TYPE=Release \
                -DCMAKE_INSTALL_PREFIX="$out" \
                -DCMAKE_INSTALL_LIBDIR=lib \
                "$@"
            cmake --build "$name-build" -j "$NIX_BUILD_CORES"
            cmake --install "$name-build"
        }

        subproject kirigami-platform
        ${lib.optionalString withLaunch ''
            subproject launch -DNG_LAUNCH_AUTOSTART_DIR="$out/etc/xdg/autostart"
        ''}

        ## Read by startplasma from every XDG config dir at login. Wrapped KDE
        ## apps prefix their own plugin dirs (qqc2-desktop-style's included)
        ## to QT_PLUGIN_PATH, so under the org.kde.desktop name the stand-in
        ## loses to the stock plugin; under Aurora — the only look in which it
        ## changes anything — QT_QUICK_CONTROLS_STYLE=org.kde.breezeng makes
        ## Kirigami ask for org.kde.breezeng.so, a name only this package has.
        mkdir -p "$out/etc/xdg/plasma-workspace/env"
        cat > "$out/etc/xdg/plasma-workspace/env/breeze-ng-kirigami.sh" << EOF
        # Breeze NG: Aurora for Kirigami applications (ng/kirigami-platform/README.md)
        export QT_PLUGIN_PATH="$out/lib/breeze-ng-kirigami\''${QT_PLUGIN_PATH:+:\$QT_PLUGIN_PATH}"
        # Aurora's Qt Quick Controls style (selects joined to their lists): only when Aurora is the user's look
        export QML_IMPORT_PATH="$out/lib/breeze-ng-qml\''${QML_IMPORT_PATH:+:\$QML_IMPORT_PATH}"
        breezengrc="\''${XDG_CONFIG_HOME:-\$HOME/.config}/breezengrc"
        if [ -z "\$QT_QUICK_CONTROLS_STYLE" ] && grep -qs "^Variant=Aurora" "\$breezengrc"; then
            export QT_QUICK_CONTROLS_STYLE=org.kde.breezeng
        fi
        EOF

        cd ..

        ## Upstream's private-prefix step (see privatePaths above).
        for p in ${lib.escapeShellArgs privatePaths}; do
            if [ -e "$out/$p" ]; then
                mkdir -p "$out/opt/breeze-ng/$(dirname "$p")"
                mv "$out/$p" "$out/opt/breeze-ng/$p"
            fi
        done

        ## Plasma styles (panel popups, launcher), colour schemes and global
        ## themes, installed by hand in upstream's packages too.
        for v in soft glass aurora; do
            python3 ng/plasma-style/make-plasma-style.py "$v" \
                "$out/share/plasma/desktoptheme/breeze-ng-$v"
        done
        install -Dm644 -t "$out/share/color-schemes" ng/color-schemes/BreezeNG*.colors
        mkdir -p "$out/share/plasma/look-and-feel"
        cp -r ng/look-and-feel/org.morzilla.breezeng.* "$out/share/plasma/look-and-feel/"
        install -Dm644 -t "$out/share/doc/breeze-ng" NG.md

        unexpected="$(cd "$out" && find . -path ./opt -prune -o ! -type d -printf '%P\n' \
            | grep -Ev '^(${exposed})$' || true)"
        if [ -n "$unexpected" ]; then
            echo "breeze-ng: unlisted files in \$out (add them to privatePaths or exposed):" >&2
            echo "$unexpected" >&2
            exit 1
        fi
    '';

    meta = {
        description = "Breeze widget style and window decoration with three looks: Soft, Glass and Aurora Glass";
        homepage = "https://github.com/Morzilla/breeze-ng";
        changelog = "https://github.com/Morzilla/breeze-ng/commits/${manifest.rev}";
        license = with lib.licenses; [ bsd3 cc0 gpl2Only gpl2Plus gpl3Only lgpl2Plus lgpl21Plus mit ];
        platforms = lib.platforms.linux;
    };
}

# <> #
