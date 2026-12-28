self: pkgs:
let
    # Version, build number and checksum come from manifest.json — refresh it
    # with `sh update.sh [version]` (same workflow as packages/claude-desktop and
    # packages/vivaldi-snapshot), then rebuild. nxup refreshes it to the newest
    # release and builds it through verify.nix first, so a bump that breaks the
    # JCEF fixup below is rolled back instead of failing the rebuild.
    #
    # This overlay is the whole PhpStorm override — system/nixpkgs.nix only
    # imports it, so verify.nix builds the same derivation the rebuild uses.
    manifest = pkgs.lib.importJSON ./manifest.json;
    baseUrl = "https://download.jetbrains.com/webide";

    # <nixpkgs> in NIX_PATH is permanently mapped to the stable nixos channel
    # (nixpkgs=/nix/.../channels/nixos), so we use the explicit path to root's
    # nixpkgs channel (nixpkgs-unstable), which has the newest PhpStorm derivation.
    unstable = import /nix/var/nix/profiles/per-user/root/channels/nixpkgs {
        config = {
            allowUnfree = true;
            # WLToolkit: run the IDE as a native Wayland client (no XWayland). Declared
            # here so it no longer depends on the per-version custom vmoptions file in
            # ~/.config/JetBrains/PhpStorm<ver>/phpstorm64.vmoptions.
            # Small -Xms: the heap grows on demand up to -Xmx instead of pinning
            # the full 6 GiB from launch.
            jetbrains.vmopts = ''
-server
-Xms1024m
-Xmx6144m
-Dawt.toolkit.name=WLToolkit
-Dide.browser.jcef.gpu.disable=true
            '';
        };
        system = pkgs.stdenv.hostPlatform.system;
    };

    src = pkgs.fetchurl {
        url = "${baseUrl}/${manifest.filename}";
        inherit (manifest) sha256;
    };

    # The JetBrains Runtime from PhpStorm's own tarball, in place of nixpkgs'
    # source-built jetbrains.jdk-no-jcef. Since 2026-12-25 that build inherits
    # openjdk's --with-vendor-name=NixOS, and the IDE only accepts a runtime whose
    # vendor contains "JetBrains" ("Please consider switching to the bundled Java
    # runtime"). -Djava.vm.vendor cannot override it. This one also always matches
    # the IDE release in the manifest.
    jbr = unstable.stdenv.mkDerivation (finalAttrs: {
        pname = "phpstorm-jbr";
        inherit (manifest) version;
        inherit src;

        nativeBuildInputs = [ unstable.autoPatchelfHook ];

        buildInputs = runtimeLibs;

        # autoPatchelf only sees linked libraries; the JBR also dlopens some of
        # these (fontconfig, cups, GL, Wayland cursor), from its libraries rather
        # than its executables, so every file gets them in its RUNPATH.
        appendRunpaths = [ (unstable.lib.makeLibraryPath runtimeLibs) ];

        dontUnpack = true;
        dontStrip = true;

        installPhase = ''
            runHook preInstall
            mkdir -p $out
            tar -xzf $src -C $out --strip-components=2 --wildcards '*/jbr/*'
            runHook postInstall
        '';

        # mkJetBrainsProduct reads jdk.home, as on nixpkgs' JDKs.
        passthru.home = finalAttrs.finalPackage.outPath;
    });

    runtimeLibs = with unstable; [
        alsa-lib
        cups
        fontconfig
        freetype
        libGL
        libx11
        libxcursor
        libxdamage
        libxext
        libxi
        libxkbcommon
        libxrandr
        libxrender
        libxtst
        libxxf86vm
        speechd-minimal
        stdenv.cc.cc
        vulkan-loader
        wayland
        zlib
    ];
in
{
    # Top-level `phpstorm` (pkgs/by-name since nixpkgs 2026-11-19); the old
    # `jetbrains.phpstorm` is now an alias that only adds a rename warning.
    # `config.jetbrains.vmopts` still applies: by-name phpstorm is built with
    # `jetbrains.mkJetBrainsProduct`, which receives it.
    phpstorm = (unstable.phpstorm.override {
        jetbrains = unstable.jetbrains // { jdk-no-jcef = jbr; };
    }).overrideAttrs (old: {
        inherit (manifest) version;
        buildNumber = manifest.build;
        inherit src;

        # 2026.2 bundles JCEF as an IDE plugin (jcef-plugin) instead of shipping it
        # inside the JBR, so libcef.so's Chromium dependencies must be patched to
        # real store paths. libjawt.so is supplied by the JVM at runtime.
        buildInputs =
            (old.buildInputs or [ ])
            ++ (with unstable; [
                alsa-lib
                at-spi2-atk
                at-spi2-core
                atk
                cairo
                cups
                dbus
                expat
                libdrm
                libgbm
                libx11
                libxcb
                libxcomposite
                libxdamage
                libxext
                libxfixes
                libxkbcommon
                libxrandr
                nspr
                nss
                pango
                udev
            ]);
        autoPatchelfIgnoreMissingDeps = [ "libjawt.so" ];

        # nixpkgs deletes the remote-dev selfcontained libs from $out only after
        # install; auto-patchelf still finds them in the /build source tree during
        # fixup and writes dangling /build RPATHs. Remove them up front so the
        # buildInputs above are used instead.
        postPatch = (old.postPatch or "") + ''
rm -rf plugins/remote-dev-server/selfcontained
        '';
    });
}

# <> #
