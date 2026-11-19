# snapd-dinit

snapd ported to run without systemd, tested on Artix Linux with dinit.

    ./install.sh            first-time setup (builds and installs the package, enables the services)
    ./update.sh [version]   rebuild against a newer snapd release (FORCE=1, DRY_RUN=1)
    ./uninstall.sh [-y]     remove all snaps, the services and the package
    ./shellpath.sh add      put snap apps on PATH in every installed shell

How it works, the patches, the dinit services, theme/cursor handling and known
limitations: see [pkg/README.md](pkg/README.md).
*made with ai btw (claude)*
