#!/usr/bin/env bash
# harden.sh — take away what container root does not need. Sourced by bin/minibox (for `exec`)
# and by container-init.sh; defines functions only.
#
# OS concept: PROTECTION. Namespaces limit what a process can SEE and cgroups what it can USE;
# this file limits what it may ASK THE KERNEL TO DO:
#
#   capabilities  Linux splits root's power into ~40 separate privileges. We remove all but the
#                 few that ordinary programs need from the bounding set, which no exec() can
#                 grow again. uid 0 in the container is then much weaker than uid 0 on the host.
#   no_new_privs  setuid programs and file capabilities can no longer raise privileges.
#   seccomp       a small BPF program the kernel runs on EVERY system call of the container; it
#                 answers "allow" or "fail with EPERM". Blocks calls that administer the machine.
#
# The host's setpriv(1) applies all three and then execs the command. The container's image does
# not contain setpriv, so it is bind-mounted (with its libraries) read-only at MB_TOOLS.

MB_TOOLS=/dev/.minibox      # path inside the container

# What is kept. Same idea as Docker's default list, minus mknod and audit_write.
MB_KEEP_CAPS=(chown dac_override fowner fsetid kill setgid setuid setpcap setfcap
              net_bind_service sys_chroot)

# System calls answered with EPERM (x86_64 numbers): mounting, namespaces, kernel modules, kexec,
# swap, reboot, the clock, host/domain name, kernel keyring, BPF, perf, io_uring, raw I/O ports.
MB_DENY_SYSCALLS=(
    155 165 166 428 429 430 431 432 433 442   # pivot_root mount umount2 open_tree move_mount fs*
    272 308                                   # unshare setns
    174 175 176 313 246 320                   # create/init/delete/finit_module kexec_*
    167 168 169 163 179                       # swapon swapoff reboot acct quotactl
    164 227 305 170 171                       # settimeofday clock_settime/adjtime set*name
    248 249 250 321 298 323                   # keyring calls, bpf, perf_event_open, userfaultfd
    425 426 427 303 304 172 173 103           # io_uring_*, *_handle_at, iopl ioperm, syslog
)

# setpriv grew --seccomp-filter in util-linux 2.41; the numbers above are for x86_64 only.
harden_seccomp_supported() {
    [[ "$(uname -m)" == x86_64 ]] && [[ "$(setpriv --help 2>&1)" == *--seccomp-filter* ]]
}

# One BPF instruction (struct sock_filter, 8 bytes, little endian): code, jump-if-true,
# jump-if-false, constant.
_bpf() {
    local hex
    printf -v hex '\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x' \
        $(( $1 & 255 )) $(( $1 >> 8 )) "$2" "$3" \
        $(( $4 & 255 )) $(( $4 >> 8 & 255 )) $(( $4 >> 16 & 255 )) $(( $4 >> 24 & 255 ))
    # shellcheck disable=SC2059  # the escapes are the data
    printf "$hex"
}

# Print the compiled filter. The kernel passes it struct seccomp_data:
#   offset 0: syscall number, offset 4: architecture, offset 16: first argument.
# Jumps are relative to the next instruction and only go forward, so a filter always ends.
harden_seccomp_filter() {
    local LD=0x20 JEQ=0x15 JGE=0x35 JSET=0x45 RET=0x06
    local ALLOW=0x7fff0000 KILL=0x80000000 EPERM=0x00050001 ENOSYS=0x00050026
    local n=${#MB_DENY_SYSCALLS[@]} i=7 nr
    # Positions of the instructions after the list (allow is at 7 + n).
    local clone=$(( 8 + n )) deny=$(( 11 + n )) enosys=$(( 12 + n ))

    _bpf $LD 0 0 4                                # 0: A = architecture
    _bpf $JEQ 1 0 0xC000003E                      # 1: x86_64? skip the next line
    _bpf $RET 0 0 $KILL                           # 2: other ABIs number their calls differently
    _bpf $LD 0 0 0                                # 3: A = system call number
    _bpf $JGE $(( deny - 5 )) 0 0x40000000        # 4: x32 ABI → deny
    _bpf $JEQ $(( enosys - 6 )) 0 435             # 5: clone3 → "not implemented"; libc uses clone
    _bpf $JEQ $(( clone - 7 )) 0 56               # 6: clone → look at its flags
    for nr in "${MB_DENY_SYSCALLS[@]}"; do        # 7…: the list above
        _bpf $JEQ $(( deny - i - 1 )) 0 "$nr"
        i=$(( i + 1 ))
    done
    _bpf $RET 0 0 $ALLOW                          # allow: everything else
    _bpf $LD 0 0 16                               # clone: A = flags
    _bpf $JSET 1 0 0x7E020000                     #        any CLONE_NEW* bit? → deny
    _bpf $RET 0 0 $ALLOW                          #        a normal fork or thread
    _bpf $RET 0 0 $EPERM                          # deny
    _bpf $RET 0 0 $ENOSYS                         # enosys
}

# Put setpriv, its libraries and the filter in <root>/dev/.minibox. That is a mount of its own,
# made read-only, so the container can neither change nor rename it: `minibox exec` runs the
# setpriv found there with full privileges.
harden_install_tools() {
    local dir="$1$MB_TOOLS" bin lib
    mkdir "$dir"
    mount -t tmpfs -o mode=755,nosuid,nodev,size=64k tmpfs "$dir"
    mkdir "$dir/oldroot"
    if harden_seccomp_supported; then harden_seccomp_filter >"$dir/seccomp.bpf"; fi
    bin="$(readlink -f "$(command -v setpriv)")"
    _harden_bind "$bin" "$dir/setpriv"
    while read -r lib; do
        case "$lib" in
            */ld-linux*|*/ld-musl*) _harden_bind "$lib" "$dir/ld.so" ;;
            *) _harden_bind "$lib" "$dir/$(basename "$lib")" ;;
        esac
    done < <(ldd "$bin" | grep -o '/[^ ]*')
    mount -o remount,bind,ro "$dir"
}

_harden_bind() {
    touch "$2"
    mount --bind -o ro "$(readlink -f "$1")" "$2"
}

# Set MB_HARDEN to the command prefix that drops privileges and runs what follows it.
# <net> = 1 also keeps net_raw (ping): only for a container with its own network namespace.
# <seccomp> = 1 if the filter file was installed.
harden_prefix() {
    local net="$1" seccomp="$2" caps="-all" c
    for c in "${MB_KEEP_CAPS[@]}"; do caps+=",+$c"; done
    (( net == 0 )) || caps+=",+net_raw"
    MB_HARDEN=("$MB_TOOLS/ld.so" --library-path "$MB_TOOLS" "$MB_TOOLS/setpriv"
               --bounding-set="$caps" --inh-caps=-all --no-new-privs)
    (( seccomp == 0 )) || MB_HARDEN+=(--seccomp-filter "$MB_TOOLS/seccomp.bpf")
    MB_HARDEN+=(--)
}

# Kernel settings in /proc are not namespaced: make them read-only, hide the sensitive files.
harden_proc() {
    local proc="$1/proc" p
    for p in sys sysrq-trigger irq bus fs; do
        [[ -e "$proc/$p" ]] || continue
        mount --bind "$proc/$p" "$proc/$p"
        mount -o remount,bind,ro "$proc/$p"
    done
    for p in kcore keys timer_list; do
        [[ ! -e "$proc/$p" ]] || mount --bind /dev/null "$proc/$p"
    done
}

# Make <root> the root of the whole mount namespace, then detach the host's file system from it.
# chroot(2) only changes where one process starts looking up paths, the host's tree stays
# mounted; after pivot_root(2) + umount it does not exist in this namespace at all.
# The kernel moves every process that still had the old root (this shell too) to the new one, so
# afterwards the host's commands are gone and only bash builtins are usable.
#
# perl (an essential package on Debian/Ubuntu) makes the two system calls directly: newer Ubuntu
# releases do not install the pivot_root command, and umount(8) would write to the container's /run.
harden_pivot_root() {
    local old="$MB_TOOLS/oldroot" pivot=155 umount2=166          # system call numbers, x86_64
    [[ "$(uname -m)" == x86_64 ]] || { pivot=41; umount2=39; }   # arm64
    cd "$1" || return 1
    # MNT_DETACH (2) = lazy: detach now, free when the last user (perl, this shell) is gone.
    # shellcheck disable=SC2016  # these are perl variables
    perl -e '($pivot, $umount2, $new, $old) = ($ARGV[0] + 0, $ARGV[1] + 0, ".", $ARGV[2]);
             $put_old = ".$old";
             syscall($pivot, $new, $put_old) == 0 or die "minibox: pivot_root: $!\n";
             chdir "/";
             syscall($umount2, $old, 2) == 0 or die "minibox: umount old root: $!\n";' \
        "$pivot" "$umount2" "$old" || return 1
    cd / || return 1
}
