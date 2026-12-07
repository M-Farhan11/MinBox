#!/usr/bin/env bats
# Integration tests for `minibox run` (Phase 2: namespaces + overlayfs + chroot). Needs root and
# the Alpine tarball from scripts/fetch-alpine.sh.

bats_require_minimum_version 1.5.0
load helpers

setup_file() {
    [[ $EUID -eq 0 ]] || return 0
    tarball="$(alpine_tarball)" || return 0
    [[ -n "$tarball" ]] || return 0
    export MINIBOX_ROOT="$BATS_FILE_TMPDIR/root"
    bash "$MB" image import alpine "$tarball" >/dev/null 2>&1
}

teardown_file() {
    # Safety net: nothing should be mounted, but never leave mounts behind in /tmp.
    findmnt -rn -o TARGET | grep -F "$BATS_FILE_TMPDIR" | sort -r | xargs -r umount -l || true
}

setup() {
    require_root_or_skip
    [[ -n "$(alpine_tarball)" ]] || skip "no Alpine tarball (run scripts/fetch-alpine.sh)"
    export MINIBOX_ROOT="$BATS_FILE_TMPDIR/root"
}

last_id() { jq -rs 'sort_by(.created_at) | last | .id' "$MINIBOX_ROOT"/containers/*.json; }

@test "PID namespace: the command is PID 1" {
    run bash "$MB" run alpine sh -c 'echo $$'
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
}

@test "PID namespace + private /proc: only the container's processes are visible" {
    run bash "$MB" run alpine sh -c 'ls /proc | grep -c "^[0-9]"'
    [ "$status" -eq 0 ]
    [ "$output" -le 3 ]     # sh, ls, grep
}

@test "UTS namespace: hostname is the container ID, host hostname unchanged" {
    before="$(hostname)"
    run bash "$MB" run alpine hostname
    [ "$status" -eq 0 ]
    [ "$output" = "$(last_id)" ]
    [ "$(hostname)" = "$before" ]
}

@test "namespaces differ from the host's (pid, mnt, uts, ipc)" {
    for ns in pid mnt uts ipc; do
        host="$(readlink /proc/self/ns/$ns)"
        run bash "$MB" run alpine readlink /proc/self/ns/$ns
        [ "$status" -eq 0 ]
        [ "$output" != "$host" ]
    done
}

@test "exit code of the command is returned and recorded" {
    run bash "$MB" run alpine sh -c 'exit 7'
    [ "$status" -eq 7 ]
    id="$(last_id)"
    [ "$(jq -r .status "$MINIBOX_ROOT/containers/$id.json")" = exited ]
    [ "$(jq -r .exit_code "$MINIBOX_ROOT/containers/$id.json")" = 7 ]
}

@test "missing command inside the image returns 127" {
    run -127 bash "$MB" run alpine /no/such/binary
    [ "$status" -eq 127 ]
}

@test "overlayfs copy-on-write: writes go to upper, image untouched, deletes become whiteouts" {
    run bash "$MB" run alpine sh -c 'echo hello > /etc/cow-test && rm /etc/motd && cat /etc/cow-test'
    [ "$status" -eq 0 ]
    [ "$output" = hello ]
    id="$(last_id)"
    upper="$MINIBOX_ROOT/overlays/$id/upper"
    lower="$MINIBOX_ROOT/images/alpine/rootfs"
    [ -f "$upper/etc/cow-test" ]
    [ ! -e "$lower/etc/cow-test" ]
    [ -f "$lower/etc/motd" ]          # deleted inside, still in the image
    [ -c "$upper/etc/motd" ]          # whiteout = 0/0 character device
}

@test "each container starts from a clean image" {
    bash "$MB" run alpine sh -c 'echo x > /root/marker'
    run bash "$MB" run alpine ls /root/marker
    [ "$status" -ne 0 ]
}

@test "private /dev with basic device nodes" {
    run bash "$MB" run alpine sh -c 'echo test > /dev/null && head -c4 /dev/urandom | wc -c'
    [ "$status" -eq 0 ]
    [ "$output" = 4 ]
}

@test "lifecycle events and no mounts left after exit" {
    bash "$MB" run alpine true
    id="$(last_id)"
    run grep -c "\"id\":\"$id\"" "$MINIBOX_ROOT/events.log"
    [ "$output" -eq 3 ]   # created, started, exited
    run findmnt -rn -o TARGET
    [[ "$output" != *"$MINIBOX_ROOT/overlays/$id"* ]]
}

@test "unknown image and later-phase options fail cleanly" {
    run bash "$MB" run nosuchimage true
    [ "$status" -eq 1 ]; [[ "$output" == *"no such image"* ]]
    run bash "$MB" run --mem 64M alpine true
    [ "$status" -eq 1 ]; [[ "$output" == *"Phase 3"* ]]
    run bash "$MB" run --bogus alpine true
    [ "$status" -eq 1 ]
}
