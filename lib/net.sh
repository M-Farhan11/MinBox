#!/usr/bin/env bash
# net.sh — (optional) container networking: bridge mb0, veth pairs, network namespace, NAT.
#
# OS concepts: NETWORK NAMESPACE (a private copy of the network stack: interfaces, IP addresses,
# routes, iptables, ports), VIRTUAL DEVICES, ROUTING and NAT.
#
#                 host network namespace                      container network namespace
#   internet ── eth0 ── [NAT: MASQUERADE 10.88.0.0/16]
#                            │
#                   mb0 bridge 10.88.0.1/16 ── mbv3f9a1c ═══════ eth0 10.88.0.2/16
#                   (a virtual switch)          (veth pair: a virtual cable; packets sent into
#                                                one end come out of the other)
#
# `run --net` gives the container its own network namespace (unshare --net): at first it holds
# only a "lo" that is down — no way out. net_setup then plugs a veth cable between it and the
# bridge, gives the inner end an IP and a default route via 10.88.0.1. Containers on the bridge
# reach each other directly (layer 2); traffic to anywhere else is routed by the host
# (ip_forward=1) and NAT rewrites the source address to the host's own.
#
# Without --net a container shares the host's network namespace (like `docker run --net=host`).

MB_BRIDGE="${MINIBOX_BRIDGE:-mb0}"
MB_NET_PREFIX="${MINIBOX_NET_PREFIX:-10.88}"      # containers get $MB_NET_PREFIX.x.y/16
MB_NET_GATEWAY="$MB_NET_PREFIX.0.1"
MB_NET_CIDR="$MB_NET_PREFIX.0.0/16"
MB_NET_TAG="minibox:$MB_BRIDGE"                   # iptables comment: marks our rules

# Interface names are at most 15 characters: "mbv" + the 6 hex digits of the ID.
net_veth_host() { printf 'mbv%s\n' "${1#mb_}"; }
net_veth_peer() { printf 'mbc%s\n' "${1#mb_}"; }

net_require() {
    command -v ip >/dev/null       || die "--net needs 'ip' (apt install iproute2)"
    command -v iptables >/dev/null || die "--net needs 'iptables' (apt install iptables)"
}

# Add an iptables rule unless it is already there (-C checks), so this is safe to repeat.
_net_rule() {
    local table="$1"
    shift
    iptables -t "$table" -C "$@" -m comment --comment "$MB_NET_TAG" 2>/dev/null \
        || iptables -t "$table" -A "$@" -m comment --comment "$MB_NET_TAG"
}

# Create the bridge and NAT once (idempotent: every `run --net` calls it).
net_init_bridge() {
    net_require
    if ! ip link show "$MB_BRIDGE" >/dev/null 2>&1; then
        ip link add "$MB_BRIDGE" type bridge
        ip addr add "$MB_NET_GATEWAY/16" dev "$MB_BRIDGE"
    fi
    ip link set "$MB_BRIDGE" up
    # Let the host route packets between interfaces (mb0 ↔ its uplink): it acts as a router.
    echo 1 >/proc/sys/net/ipv4/ip_forward
    # Source NAT: packets from containers leaving through any other interface get the host's
    # address, so replies come back to the host, which translates them back (conntrack).
    _net_rule nat POSTROUTING -s "$MB_NET_CIDR" ! -o "$MB_BRIDGE" -j MASQUERADE
    # Some hosts (e.g. with Docker installed) drop forwarded packets by default.
    _net_rule filter FORWARD -i "$MB_BRIDGE" -j ACCEPT
    _net_rule filter FORWARD -o "$MB_BRIDGE" -j ACCEPT
}

# Pick the lowest free address and record it in the container's state. Must run inside
# state_lock: the set of used addresses must not change between reading it and claiming one.
# An address is in use while its container is created, running or paused.
net_alloc() {
    local id="$1" used n ip
    used="$(jq -rs '[.[] | select(.status == "created" or .status == "running"
                                  or .status == "paused") | .net.ip // empty] | .[]' \
            "$MB_CONTAINERS"/*.json)"
    for (( n = 2; n < 65535; n++ )); do                 # .0.1 is the bridge
        ip="$MB_NET_PREFIX.$(( n / 256 )).$(( n % 256 ))"
        grep -qxF "$ip" <<<"$used" || break
    done
    (( n < 65535 )) || die "no free IP address in $MB_NET_CIDR"
    state_update "$id" '.net = {ip: $ip, prefix: 16, gateway: $gw, bridge: $br, veth: $veth}' \
        --arg ip "$ip" --arg gw "$MB_NET_GATEWAY" --arg br "$MB_BRIDGE" \
        --arg veth "$(net_veth_host "$id")"
}

# Plug the container (whose PID 1 has host PID <pid>) into the bridge.
net_setup() {
    local id="$1" pid="$2" host peer ip
    host="$(net_veth_host "$id")"
    peer="$(net_veth_peer "$id")"
    ip="$(state_get "$id" .net.ip)"

    # 1. A veth pair: two linked virtual interfaces, both in the host namespace for now.
    ip link add "$host" type veth peer name "$peer"
    # 2. Move one end into the container's network namespace (named by any process in it).
    ip link set "$peer" netns "$pid"
    # 3. Attach the host end to the bridge (a port on the virtual switch).
    ip link set "$host" master "$MB_BRIDGE" up
    # 4. Configure the inside: setns(2) into the container's netns only (nsenter --net), so the
    #    host's `ip` binary works there. Rename to eth0, address, routes.
    nsenter --target "$pid" --net -- sh -c '
        ip link set lo up &&
        ip link set "$1" name eth0 &&
        ip addr add "$2/16" dev eth0 &&
        ip link set eth0 up &&
        ip route add default via "$3"' sh "$peer" "$ip" "$MB_NET_GATEWAY"
}

# A resolv.conf for the container: the host's nameservers, unless they are local stubs
# (127.0.0.53 of systemd-resolved is unreachable from another namespace) → public resolver.
net_resolv_conf() {
    local ns
    ns="$(awk '$1 == "nameserver" && $2 !~ /^127\./ && $2 !~ /:/ { print $2 }' \
            /etc/resolv.conf 2>/dev/null)"
    [[ -n "$ns" ]] || ns="1.1.1.1"
    # shellcheck disable=SC2086  # one line per nameserver: split on purpose
    printf 'nameserver %s\n' $ns
}

# Remove the host end of the veth (deleting one end deletes the pair). Usually already gone: when
# the container's last process exits the kernel destroys its network namespace, and with it the
# inner end — and so the whole pair. Safe to call repeatedly.
net_teardown() {
    local host
    host="$(net_veth_host "$1")"
    ip link show "$host" >/dev/null 2>&1 || return 0
    ip link del "$host" 2>/dev/null || true
}

# Remove the bridge and our iptables rules (tests, uninstall). Containers must be gone.
net_destroy() {
    local table rule
    ip link del "$MB_BRIDGE" 2>/dev/null || true
    for table in nat filter; do
        # iptables -S prints rules as '-A CHAIN … --comment "minibox:mb0" …' (shell-quoted);
        # turn each of ours into a delete.
        while read -r rule; do
            eval "iptables -t $table ${rule/-A /-D }"
        done < <(iptables -t "$table" -S 2>/dev/null \
                    | grep -E -- "--comment \"?$MB_NET_TAG\"?( |\$)" || true)
    done
}
