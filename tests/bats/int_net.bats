#!/usr/bin/env bats
# Integration tests for `run --net` (Phase 7: network namespace, veth pair, bridge, NAT).
# Uses its own bridge and subnet (mbtest0, 10.99.0.0/16) so it never disturbs mb0, and removes
# them afterwards. Needs root, iproute2, iptables and the Alpine tarball.

bats_require_minimum_version 1.5.0
load helpers

export MINIBOX_BRIDGE=mbtest0 MINIBOX_NET_PREFIX=10.99

setup_file()    { import_alpine_once; }
teardown_file() {
    remove_all_containers
    [[ $EUID -eq 0 ]] || return 0
    load_libs
    # shellcheck source=/dev/null
    source "$REPO/lib/net.sh"
    net_destroy
}
setup() {
    require_container_env
    command -v ip >/dev/null && command -v iptables >/dev/null || skip "needs iproute2 + iptables"
}

# Start a detached container on the test bridge that stays up; print its ID.
net_box() { bash "$MB" run -d --net "$@" alpine sh -c 'while :; do sleep 1; done'; }

@test "run --net: own network namespace with lo + eth0, IP and default route from state" {
    id="$(net_box)"
    ip="$(st "$id" .net.ip)"
    [[ "$ip" == 10.99.* ]]
    [ "$(st "$id" .net.gateway)" = 10.99.0.1 ]
    [ "$(readlink /proc/"$(st "$id" .pid)"/ns/net)" != "$(readlink /proc/1/ns/net)" ]

    run bash "$MB" exec "$id" ip addr
    [ "$status" -eq 0 ]
    [[ "$output" == *"inet $ip/16"* ]]
    # only lo and eth0: none of the host's interfaces are visible
    [ "$(grep -cE '^[0-9]+:' <<<"$output")" -eq 2 ]
    run bash "$MB" exec "$id" ip route
    [[ "$output" == *"default via 10.99.0.1 dev eth0"* ]]
}

@test "containers reach the bridge and each other; the host reaches them" {
    a="$(net_box)"
    b="$(net_box)"
    run bash "$MB" exec "$a" ping -c1 -W2 10.99.0.1
    [ "$status" -eq 0 ]
    run bash "$MB" exec "$a" ping -c1 -W2 "$(st "$b" .net.ip)"
    [ "$status" -eq 0 ]
    run ping -c1 -W2 "$(st "$a" .net.ip)"
    [ "$status" -eq 0 ]
}

@test "host end of the veth is on the bridge; NAT rule installed" {
    id="$(net_box)"
    run ip -o link show master mbtest0
    [[ "$output" == *"mbv${id#mb_}"* ]]
    run iptables -t nat -S POSTROUTING
    [[ "$output" == *"10.99.0.0/16"*"MASQUERADE"* ]]
    [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ]
}

@test "without --net the container shares the host's network namespace" {
    run bash "$MB" run alpine readlink /proc/self/ns/net
    [ "$status" -eq 0 ]
    [ "$output" = "$(readlink /proc/self/ns/net)" ]
    [ "$(st "$(last_id)" .net)" = null ]
}

@test "the user's command starts only after the network is up" {
    # The very first thing the command does is read its address: it must already be there.
    run bash "$MB" run --net alpine sh -c 'ip addr show eth0 | grep -c "inet 10.99"'
    [ "$status" -eq 0 ]
    [ "$output" = 1 ]
}

@test "IP allocation under the lock: 6 parallel run --net get distinct addresses" {
    before="$(ls "$MINIBOX_ROOT"/containers | wc -l)"
    for _ in 1 2 3 4 5 6; do net_box >/dev/null & done
    wait
    ips="$(jq -r 'select(.status == "running") | .net.ip // empty' "$MINIBOX_ROOT"/containers/*.json)"
    [ "$(ls "$MINIBOX_ROOT"/containers | wc -l)" -eq $(( before + 6 )) ]
    [ "$(sort <<<"$ips" | uniq -d | wc -l)" -eq 0 ]
}

@test "stop and rm remove the veth; the address is reused" {
    remove_all_containers
    id="$(net_box)"
    ip="$(st "$id" .net.ip)"
    bash "$MB" stop -t 0 "$id"
    status_is "$id" stopped
    run ip link show "mbv${id#mb_}"
    [ "$status" -ne 0 ]
    id2="$(net_box)"
    [ "$(st "$id2" .net.ip)" = "$ip" ]       # a stopped container no longer holds its address
    bash "$MB" rm -f "$id2"
    run ip link show "mbv${id2#mb_}"
    [ "$status" -ne 0 ]
}

@test "DNS: the container gets a resolv.conf without loopback stubs" {
    id="$(net_box)"
    run bash "$MB" exec "$id" cat /etc/resolv.conf
    [ "$status" -eq 0 ]
    [[ "$output" == nameserver* ]]
    [[ "$output" != *"127."* ]]
}
