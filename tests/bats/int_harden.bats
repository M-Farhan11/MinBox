#!/usr/bin/env bats
# Integration tests for lib/harden.sh: capabilities, no_new_privs, seccomp, pivot_root, /proc.

bats_require_minimum_version 1.5.0
load helpers

setup_file()    { import_alpine_once; }
teardown_file() { remove_all_containers; }
setup()         { require_container_env; }

has_seccomp() { [[ "$(uname -m)" == x86_64 && "$(setpriv --help)" == *--seccomp-filter* ]]; }

@test "container root keeps only the listed capabilities" {
    run bash "$MB" run alpine grep -E '^Cap(Prm|Eff|Bnd|Inh|Amb)' /proc/self/status
    [ "$status" -eq 0 ]
    # chown dac_override fowner fsetid kill setgid setuid setpcap net_bind_service sys_chroot setfcap
    [ "$(grep -c 00000000800405fb <<<"$output")" -eq 3 ]
    [ "$(grep -c 0000000000000000 <<<"$output")" -eq 2 ]
}

@test "no_new_privs and the seccomp filter are active" {
    run bash "$MB" run alpine cat /proc/self/status
    [[ "$output" == *$'NoNewPrivs:\t1'* ]]
    has_seccomp || skip "setpriv without --seccomp-filter"
    [[ "$output" == *$'Seccomp:\t2'* ]]
}

@test "administrative operations fail inside, ordinary ones work" {
    run bash "$MB" run alpine mount -t tmpfs none /mnt
    [ "$status" -ne 0 ]
    run bash "$MB" run alpine unshare -U true
    [ "$status" -ne 0 ]
    run bash "$MB" run alpine mknod /tmp/n c 1 3
    [ "$status" -ne 0 ]
    run bash "$MB" run alpine hostname other
    [ "$status" -ne 0 ]
    run bash "$MB" run alpine sh -c 'touch /f && chown 1000:1000 /f && su nobody -s /bin/sh -c id && (sleep 0 & wait) && echo fine'
    [ "$status" -eq 0 ]
    [[ "$output" == *"uid=65534"*fine ]]
}

@test "host kernel settings are read-only inside" {
    before="$(cat /proc/sys/vm/swappiness)"
    run bash "$MB" run alpine sh -c 'echo 1 >/proc/sys/vm/swappiness'
    [ "$status" -ne 0 ]
    [ "$(cat /proc/sys/vm/swappiness)" = "$before" ]
}

@test "pivot_root: the host's file system is not mounted in the container" {
    run bash "$MB" run alpine cat /proc/self/mountinfo
    [ "$status" -eq 0 ]
    [ "$(awk '$5 == "/"' <<<"$output" | wc -l)" -eq 1 ]
    [[ "$(awk '$5 == "/"' <<<"$output")" == *" overlay "* ]]
    ! grep -q oldroot <<<"$output"
    run bash "$MB" run alpine ls /dev/.minibox/oldroot
    [ -z "$output" ]
}

@test "the environment is clean" {
    SECRET=hunter2 run bash "$MB" run alpine env
    [[ "$output" != *hunter2* && "$output" != *MB_* ]]
    [[ "$output" == *HOME=/root* && "$output" == *PATH=/usr/local/sbin* ]]
}

@test "exec gets the same restrictions as the container" {
    id="$(bash "$MB" run -d alpine sleep 60)"
    want="$(grep -E '^(CapEff|CapBnd|NoNewPrivs|Seccomp):' "/proc/$(st "$id" .pid)/status")"
    run bash "$MB" exec "$id" grep -E '^(CapEff|CapBnd|NoNewPrivs|Seccomp):' /proc/self/status
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
    run bash "$MB" exec "$id" sh -c 'mv /dev/.minibox /dev/x || echo x >/dev/.minibox/setpriv'
    [ "$status" -ne 0 ]
    bash "$MB" rm -f "$id"
}

@test "an image with a symlink in place of /demo is refused" {
    bash "$MB" run alpine ln -s /tmp /etc/demo-link
    bash "$MB" commit "$(last_id)" linked
    rm -rf "$MINIBOX_ROOT/images/linked/rootfs/demo"
    ln -s /tmp "$MINIBOX_ROOT/images/linked/rootfs/demo"
    run bash "$MB" run linked true
    [ "$status" -ne 0 ]
    [[ "$output" == *"symlink at /demo"* ]]
}
