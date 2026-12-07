#!/usr/bin/env bats
# Unit tests for lib/common.sh helpers.

load helpers

setup() { load_libs; }

@test "parse_size: units K, M, G (case-insensitive, optional B)" {
    [ "$(parse_size 4096)"  = 4096 ]
    [ "$(parse_size 512K)"  = 524288 ]
    [ "$(parse_size 512k)"  = 524288 ]
    [ "$(parse_size 64M)"   = 67108864 ]
    [ "$(parse_size 128MB)" = 134217728 ]
    [ "$(parse_size 1G)"    = 1073741824 ]
    [ "$(parse_size 1.5G)"  = 1610612736 ]
}

@test "parse_size: rejects garbage" {
    run parse_size abc;  [ "$status" -ne 0 ]
    run parse_size 12X;  [ "$status" -ne 0 ]
    run parse_size "";   [ "$status" -ne 0 ]
    run parse_size -5M;  [ "$status" -ne 0 ]
}

@test "human_size: bytes to short form" {
    [ "$(human_size 0)" = 0B ]
    [ "$(human_size 1536)" = 1.5K ]
    [ "$(human_size 134217728)" = 128M ]
}

@test "gen_id: mb_ + 6 hex chars, random" {
    a="$(gen_id)"; b="$(gen_id)"
    [[ "$a" =~ ^mb_[0-9a-f]{6}$ ]]
    [ "$a" != "$b" ]
}

@test "die: prints to stderr and exits 1" {
    run die "boom"
    [ "$status" -eq 1 ]
    [[ "$output" == *"minibox: error: boom"* ]]
}

@test "cli: help, version, unknown command" {
    run bash "$MB" help;     [ "$status" -eq 0 ]; [[ "$output" == *"Usage: minibox"* ]]
    run bash "$MB" version;  [ "$status" -eq 0 ]; [[ "$output" == minibox* ]]
    run bash "$MB" frobnicate; [ "$status" -eq 1 ]
}
