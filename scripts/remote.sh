#!/bin/bash
# Stage this revision on a remote host and build it in release mode.
#
# Usage: remote.sh build <host>
#
# Streams `git archive <sha>` to ~/.cache/roost/src/<sha>/ on the host and runs
# `swift build -c release` there. Prints the staged binary directory, which is
# what sudo gates need. Written for bash 3.2 (the macOS system bash).
set -eu
set -o pipefail

if [ "${1:-}" != "build" ]; then
    echo "usage: remote.sh build <host>" >&2
    exit 2
fi
host="${2:-}"
if [ -z "$host" ]; then
    echo "usage: remote.sh build <host>" >&2
    exit 2
fi
if [ ! -f Package.swift ]; then
    echo "remote.sh: run from the repository root" >&2
    exit 2
fi

sha="$(git rev-parse HEAD)"
case "$sha" in
*[^0-9a-f]* | "")
    echo "remote.sh: refusing unexpected sha: $sha" >&2
    exit 2
    ;;
esac
# Keep $HOME literal locally so the remote shell expands it on the host.
dest="\$HOME/.cache/roost/src/$sha"

git archive "$sha" | ssh "$host" "mkdir -p \"$dest\" && tar -x -C \"$dest\""
binpath="$(ssh "$host" "cd \"$dest\" && swift build -c release 1>&2 && swift build -c release --show-bin-path")"
printf 'staged %s:%s/roost\n' "$host" "$binpath"
