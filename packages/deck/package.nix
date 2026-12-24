{
    lib,
    stdenvNoCC,
    python3,
    makeWrapper,
    git,
    openssh,
}:

stdenvNoCC.mkDerivation {
    pname = "deck-agent";
    version = "0.1.0";

    # Local workshop project — the data hub behind the Deck Plasma cards
    # (active PhpStorm project, git status, Lando state, gulp watcher).
    # One Python file, standard library only.
    src = ../../workshop/deck/agent;

    nativeBuildInputs = [ makeWrapper ];

    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
        runHook preInstall
        install -Dm755 deck-agent.py "$out/libexec/deck-agent.py"
        # NixOS gives user services a minimal PATH (coreutils, grep, sed…), so
        # the system profile is appended: node (the same one PhpStorm runs),
        # phpstorm and docker come from there. git and ssh are pinned.
        makeWrapper ${python3.interpreter} "$out/bin/deck-agent" \
            --add-flags "$out/libexec/deck-agent.py" \
            --prefix PATH : ${lib.makeBinPath [ git openssh ]} \
            --suffix PATH : /run/wrappers/bin:/run/current-system/sw/bin
        runHook postInstall
    '';

    meta = {
        description = "Local data hub for the Deck Plasma cards: PhpStorm project, git, gulp watcher";
        license = lib.licenses.gpl2Plus;
        platforms = lib.platforms.linux;
        mainProgram = "deck-agent";
    };
}

# <> #
