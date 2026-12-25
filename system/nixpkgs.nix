{ pkgs, ... }: {
    nixpkgs = {
        hostPlatform = {
            #gcc.arch = "znver2";
            #gcc.tune = "znver2";
            system = "x86_64-linux";
        };

        buildPlatform = {
            #gcc.arch = "znver2";
            #gcc.tune = "znver2";
            system = "x86_64-linux";
        };

        config = {
            allowBroken = false;
            allowUnfree = true;

            packageOverrides = pkgs: {
                steam = pkgs.steam.override {
                    extraPkgs = pkgs: with pkgs; [
                        libgdiplus
                    ];
                };
            };
        };

        overlays = [
            # Firefox Nightly.
            (import ../../overlays/nixpkgs-mozilla/firefox-overlay.nix)

            # PhpStorm.
            (import ../packages/jetbrains)

            (import ../../overlays/default.nix)

            # rar 7.23 is a prebuilt binary; autoPatchelfHook with patchelf 0.19.2
            # leaves rar/unrar segfaulting on every run (same regression as
            # nvidia-smi, nixpkgs#576412). Ark's clirar plugin ignores the crash
            # and reports success, so "Extract and trash archive" trashed RARs
            # unextracted. Pin patchelf 0.15.2 for this build, as nixpkgs does
            # for CUDA redists. Guarded on 0.19.2, so it goes inert once patchelf
            # moves.
            (final: prev: {
                rar = prev.rar.overrideAttrs (old:
                    prev.lib.optionalAttrs (prev.patchelf.version == "0.19.2") {
                        nativeBuildInputs = [
                            (prev.patchelf.overrideAttrs {
                                version = "0.15.2";
                                src = prev.fetchurl {
                                    url = "https://github.com/NixOS/patchelf/releases/download/0.15.2/patchelf-0.15.2.tar.bz2";
                                    hash = "sha256-F3RfVkFZyOIo/EEtplogSLhGxLa0Igt3y/IkFuAvLXw=";
                                };
                            })
                        ] ++ old.nativeBuildInputs;
                    });
            })

            # proton-vpn 4.22.0 fails pythonMetadataCheckPhase: upstream's Python
            # project is "proton-vpn-gtk-app", not the derivation's pname. Same
            # change as nixpkgs#607213; drop this once that is in the channel.
            (final: prev: {
                proton-vpn = prev.proton-vpn.overrideAttrs {
                    dontCheckPythonMetadata = true;
                };
            })

            # Disable Vulkan for Chrome — incompatible with
            # --ozone-platform=wayland (NIXOS_OZONE_WL=1).
            # plasmaSupport puts Qt 6 + plasma-integration on the wrapper's
            # LD_LIBRARY_PATH/QT_PLUGIN_PATH; without it the bundled
            # libqt6_shim.so cannot load and "Use QT" silently stays Classic.
            (final: prev: {
                google-chrome = (prev.google-chrome.override {
                    commandLineArgs = "--disable-features=Vulkan";
                    plasmaSupport = true;
                });
            })
        ];
    };
}

# <> #
