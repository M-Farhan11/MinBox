# Shared bats helpers. Every test gets its own MINIBOX_ROOT, so tests never touch /var/lib/minibox.
REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
MB="$REPO/bin/minibox"

# Source the engine libraries into the test shell (for unit tests of individual functions).
load_libs() {
    export MINIBOX_ROOT="$BATS_TEST_TMPDIR/root"
    MB_HOME="$REPO"
    # shellcheck source=/dev/null
    source "$REPO/lib/common.sh"
    # shellcheck source=/dev/null
    source "$REPO/lib/state.sh"
    # shellcheck source=/dev/null
    source "$REPO/lib/image.sh"
}

require_root_or_skip() {
    [[ $EUID -eq 0 ]] || skip "needs root (run: sudo bats tests/bats)"
}

alpine_tarball() {
    compgen -G "$REPO/images/alpine-minirootfs-*.tar.gz" | head -n1
}
