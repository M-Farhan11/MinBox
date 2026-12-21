#!/usr/bin/env bats
# Integration tests for `diff` and `commit` (overlayfs upper layer → new image).

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; }

@test "diff lists added, changed and deleted files, and nothing else" {
    bash "$MB" run alpine sh -c 'mkdir "/new dir"; echo x >"/new dir/f"; echo y >>/etc/motd; rm /etc/issue'
    run bash "$MB" diff "$(last_id)"
    [ "$status" -eq 0 ]
    [ "$(sort <<<"$output")" = "$(printf '%s\n' 'A /new dir' 'A /new dir/f' 'C /etc/motd' 'D /etc/issue')" ]
}

@test "diff of a container that changed nothing is empty" {
    bash "$MB" run alpine true
    run bash "$MB" diff "$(last_id)"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "commit a stopped container: the new image has its changes, the base does not" {
    bash "$MB" run alpine sh -c 'echo hello >/greeting; rm /etc/issue'
    id="$(last_id)"
    bash "$MB" commit "$id" greeter
    ! mountpoint -q "$MINIBOX_ROOT/overlays/$id/merged"      # temporary mount released
    bash "$MB" rm "$id"                                       # the image does not need it any more
    run bash "$MB" run greeter sh -c 'cat /greeting; test -e /etc/issue || echo gone'
    [ "$status" -eq 0 ]
    [ "$output" = "$(printf 'hello\ngone')" ]
    run bash "$MB" run alpine test -e /greeting
    [ "$status" -eq 1 ]
    run bash "$MB" images
    [[ "$output" == *greeter* ]]
}

@test "commit a running container: it is thawed afterwards and /proc, /dev are not copied" {
    id="$(bash "$MB" run -d alpine sh -c 'echo live >/state; exec sleep 60')"
    wait_for 5 test -f "$MINIBOX_ROOT/overlays/$id/upper/state"
    bash "$MB" commit "$id" live
    [ "$(cat "$(cgdir "$id")/cgroup.freeze")" = 0 ]
    status_is "$id" running
    [ "$(cat "$MINIBOX_ROOT/images/live/rootfs/state")" = live ]
    [ -z "$(ls -A "$MINIBOX_ROOT/images/live/rootfs/proc")" ]
    [ ! -e "$MINIBOX_ROOT/images/live/rootfs/dev/zero" ]
    bash "$MB" rm -f "$id"
}

@test "commit refuses bad names and existing images, and leaves no temp files" {
    bash "$MB" run alpine true
    id="$(last_id)"
    run bash "$MB" commit "$id" alpine
    [ "$status" -eq 1 ]; [[ "$output" == *"already exists"* ]]
    run bash "$MB" commit "$id" "../evil"
    [ "$status" -eq 1 ]; [[ "$output" == *"invalid image name"* ]]
    run bash "$MB" commit mb_nope x
    [ "$status" -eq 1 ]
    [ -z "$(compgen -G "$MINIBOX_ROOT/images/.commit-*")" ]
}
