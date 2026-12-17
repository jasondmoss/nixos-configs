{
    lib, rustPlatform, fetchFromGitHub, fetchNpmDeps, cargo-tauri, nodejs,
    npmHooks, pkg-config, wrapGAppsHook3, aws-lc, dbus, glib-networking,
    gst_all_1, libayatana-appindicator, webkitgtk_4_1, xdg-utils, cacert, procps,
}:

let
    ## Upstream publishes each release as one merge commit on master, without
    ## a tag. Version, commit and hashes come from manifest.json — refresh it
    ## with ./update.sh, then rebuild.
    manifest = lib.importJSON ./manifest.json;
in rustPlatform.buildRustPackage (finalAttrs: {
    pname = "proton-lumo";

    inherit (manifest) version cargoHash;

    src = fetchFromGitHub {
        owner = "ProtonLumo";
        repo  = "lumo-desktop";
        inherit (manifest) rev hash;
    };

    cargoRoot = "src-tauri";
    buildAndTestSubdir = finalAttrs.cargoRoot;

    npmDeps = fetchNpmDeps {
        name = "${finalAttrs.pname}-${finalAttrs.version}-npm-deps";
        inherit (finalAttrs) src;
        hash = manifest.npmDepsHash;
    };

    strictDeps = true;
    __structuredAttrs = true;

    # The only default feature is the in-app updater; updates come from Nix.
    buildNoDefaultFeatures = true;

    postPatch = ''
        # Without this feature split, buildNoDefaultFeatures would do nothing
        # and the app would update itself outside Nix.
        if ! grep -q '^updater = \["dep:tauri-plugin-updater"' src-tauri/Cargo.toml; then
            echo "proton-lumo: the updater is no longer an optional feature" >&2
            exit 1
        fi

        # Mail: upstream lets Lumo list, search and read messages without
        # asking. Make "Ask" the default, so nothing is read before a click
        # (Settings can still change it per action). Only list_mailboxes —
        # folder names — stays automatic; any other count means upstream
        # changed its mail tools and this needs another look.
        mail=src-tauri/src/tools/connectors/proton_mail.rs
        sed -i -E '/^ *(list|search|read)_schema\(\),$/{n;s/ToolPolicy::AutoApprove/ToolPolicy::Ask/}' $mail
        if [ "$(grep -c 'ToolPolicy::AutoApprove' $mail)" != 1 ] \
            || [ "$(grep -c 'ToolPolicy::Ask' $mail)" != 5 ]; then
            echo "proton-lumo: the Proton Mail approval defaults changed upstream" >&2
            exit 1
        fi

        substituteInPlace $cargoDepsCopy/*/libappindicator-sys-*/src/lib.rs \
            --replace-fail "libayatana-appindicator3.so.1" \
                "${libayatana-appindicator}/lib/libayatana-appindicator3.so.1"

        # "Launch at login" would otherwise write the unwrapped binary's store
        # path, which breaks at the next garbage collection.
        substituteInPlace $cargoDepsCopy/*/tauri-plugin-autostart-*/src/lib.rs \
            --replace-fail "builder.set_app_path(&current_exe.display().to_string());" \
                'builder.set_app_path("${finalAttrs.meta.mainProgram}");'
    '';

    nativeBuildInputs = [
        cargo-tauri.hook
        nodejs
        npmHooks.npmConfigHook
        pkg-config
        wrapGAppsHook3
    ];

    buildInputs = [
        aws-lc
        dbus
        glib-networking
        libayatana-appindicator
        webkitgtk_4_1
        # Microphone capture for dictation.
        gst_all_1.gst-plugins-base
        gst_all_1.gst-plugins-good
    ];

    # Upstream defaults to Proton's internal development server. This origin is
    # also the only remote page the app lets use its tools and the microphone.
    #
    # LUMO_SENTRY_DSN_KEY_LINUX stays unset on purpose: without a key compiled
    # in, the app's native crash reporting is off.
    env.LUMO_URL = "https://lumo.proton.me";

    postInstall = ''
        # The bundler files the 256px icon in the directory for 512px HiDPI icons.
        mv $out/share/icons/hicolor/256x256{@2,}
        install -Dm644 src-tauri/icons/icon.png $out/share/icons/hicolor/512x512/apps/lumo-desktop.png

        # The window's Wayland app ID is "lumo-desktop" and KWin looks for a
        # desktop file of that name, so the title bar showed a generic icon.
        # Hidden alias rather than a rename: notifications use "lumo".
        {
            grep -v '^MimeType=' $out/share/applications/lumo.desktop
            echo "NoDisplay=true"
        } > $out/share/applications/lumo-desktop.desktop
    '';

    # Sign-in happens in the default browser.
    preFixup = ''
        gappsWrapperArgs+=(--suffix PATH : ${lib.makeBinPath [ xdg-utils ]})
    '';

    nativeCheckInputs = [
        cacert  # reqwest refuses to build a client without CA certificates
        procps  # the shell connector tests call ps
    ];

    # The test suite covers the approval gate, so it stays on. Debug profile,
    # as upstream runs it; release would link every test binary with fat LTO.
    checkType = "debug";
    checkFeatures = [ "test-utils" ];

    meta = {
        description = "Desktop app for Lumo, Proton's AI assistant";
        homepage    = "https://proton.me/lumo";
        changelog   = "https://github.com/ProtonLumo/lumo-desktop/blob/${manifest.rev}/changelog.md";
        license     = lib.licenses.gpl3Only;
        mainProgram = "lumo-desktop";
        platforms   = lib.platforms.linux;
    };
})

# <> #
