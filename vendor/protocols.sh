#!/bin/sh
# Turns proto/*.xml into C for the window manager (server) and shell (client).
set -e
mkdir -p "$1/server" "$1/client"
for x in proto/server/*.xml; do
    .deps/bin/wayland-scanner server-header "$x" "$1/server/$(basename "$x" .xml)-protocol.h"
done
for x in proto/*.xml; do
    n=$(basename "$x" .xml)
    .deps/bin/wayland-scanner server-header "$x" "$1/server/$n-protocol.h"
    .deps/bin/wayland-scanner client-header "$x" "$1/client/$n-client-protocol.h"
    .deps/bin/wayland-scanner private-code "$x" "$1/client/$n.c"
done
