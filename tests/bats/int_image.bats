#!/usr/bin/env bats
# Integration tests for `minibox image ...` (root).

load helpers

setup() {
    require_root_or_skip
    export MINIBOX_ROOT="$BATS_TEST_TMPDIR/root"
    # A tiny fake rootfs: just enough to pass the /bin/sh sanity check.
    mkdir -p "$BATS_TEST_TMPDIR/fake/bin" "$BATS_TEST_TMPDIR/fake/etc"
    echo '#!/bin/true' > "$BATS_TEST_TMPDIR/fake/bin/sh"
    tar -czf "$BATS_TEST_TMPDIR/fake.tar.gz" -C "$BATS_TEST_TMPDIR/fake" .
    mkdir -p "$BATS_TEST_TMPDIR/notroot/x"
    tar -czf "$BATS_TEST_TMPDIR/notroot.tar.gz" -C "$BATS_TEST_TMPDIR/notroot" .
}

@test "import, list and remove an image" {
    run bash "$MB" image import fake "$BATS_TEST_TMPDIR/fake.tar.gz"
    [ "$status" -eq 0 ]
    [ -f "$MINIBOX_ROOT/images/fake/rootfs/bin/sh" ]
    [ "$(jq -r .name "$MINIBOX_ROOT/images/fake/meta.json")" = fake ]

    run bash "$MB" images
    [[ "$output" == *fake* ]]

    run bash "$MB" image rm fake
    [ "$status" -eq 0 ]
    [ ! -e "$MINIBOX_ROOT/images/fake" ]
}

@test "import rejects duplicates, bad names, missing files and non-rootfs tarballs" {
    bash "$MB" image import fake "$BATS_TEST_TMPDIR/fake.tar.gz"
    run bash "$MB" image import fake "$BATS_TEST_TMPDIR/fake.tar.gz";    [ "$status" -eq 1 ]; [[ "$output" == *"already exists"* ]]
    run bash "$MB" image import Bad/Name "$BATS_TEST_TMPDIR/fake.tar.gz"; [ "$status" -eq 1 ]; [[ "$output" == *"invalid image name"* ]]
    run bash "$MB" image import other /no/such.tar.gz;                    [ "$status" -eq 1 ]
    run bash "$MB" image import other "$BATS_TEST_TMPDIR/notroot.tar.gz"; [ "$status" -eq 1 ]; [[ "$output" == *"/bin/sh"* ]]
    # failed import leaves nothing behind
    [ -z "$(ls -A "$MINIBOX_ROOT/images" | grep -v '^fake$')" ]
}
