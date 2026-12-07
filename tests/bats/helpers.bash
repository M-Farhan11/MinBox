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

# ---- shared setup for suites that run containers (int_run, int_limits, int_lifecycle) ----------

# setup_file: one MINIBOX_ROOT per file with the Alpine image imported.
import_alpine_once() {
    [[ $EUID -eq 0 ]] || return 0
    local tarball
    tarball="$(alpine_tarball)" || return 0
    [[ -n "$tarball" ]] || return 0
    export MINIBOX_ROOT="$BATS_FILE_TMPDIR/root"
    bash "$MB" image import alpine "$tarball" >/dev/null 2>&1
}

# setup: skip unless root + tarball, point at the file's MINIBOX_ROOT.
require_container_env() {
    require_root_or_skip
    [[ -n "$(alpine_tarball)" ]] || skip "no Alpine tarball (run scripts/fetch-alpine.sh)"
    export MINIBOX_ROOT="$BATS_FILE_TMPDIR/root"
}

# teardown_file: remove every container this file created (processes, cgroups, mounts), then
# lazily unmount anything still left under the temp dir.
remove_all_containers() {
    [[ $EUID -eq 0 && -d "$BATS_FILE_TMPDIR/root/containers" ]] || return 0
    export MINIBOX_ROOT="$BATS_FILE_TMPDIR/root"
    local f
    for f in "$MINIBOX_ROOT"/containers/*.json; do
        [[ -f "$f" ]] && bash "$MB" rm -f "$(jq -r .id "$f")" >/dev/null 2>&1
    done
    findmnt -rn -o TARGET | grep -F "$BATS_FILE_TMPDIR" | sort -r | xargs -r umount -l || true
}

# Newest container ID.
last_id() { jq -rs 'sort_by(.created_at) | last | .id' "$MINIBOX_ROOT"/containers/*.json; }

# Field of a container's state: st <id> <jq filter>
st() { jq -r "$2" "$MINIBOX_ROOT/containers/$1.json"; }

status_is() { [ "$(st "$1" .status)" = "$2" ]; }

cgdir() { printf '/sys/fs/cgroup/minibox/%s\n' "$1"; }

# Poll until a command succeeds: wait_for <secs> <cmd...>
wait_for() {
    local secs="$1" i
    shift
    for (( i = 0; i < secs * 10; i++ )); do
        "$@" && return 0
        sleep 0.1
    done
    "$@"
}
