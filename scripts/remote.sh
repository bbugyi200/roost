#!/bin/bash
# Stage this revision on a remote host and build it in release mode.
#
# Usage: remote.sh build <host>
#
# Streams `git archive <sha>` to ~/.cache/roost/src/<sha>/ on the host, runs
# `swift build -c release` there, then runs scripts/bundle.sh on the host with
# --build computed locally. Prints staged roost, roostd, and Roost.app paths
# plus the staged source dir, which is what sudo gates need.
# Written for bash 3.2 (the macOS system bash).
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

if [ -d .git ]; then
    build_n="$(git rev-list --count HEAD 2>/dev/null || true)"
else
    build_n=""
fi
case "$build_n" in
    ''|*[^0-9]*) build_n="0" ;;
esac

git archive "$sha" | ssh "$host" "mkdir -p \"$dest\" && tar -x -C \"$dest\""
binpath="$(ssh "$host" "cd \"$dest\" && swift build -c release 1>&2 && swift build -c release --show-bin-path")"
# Bundle Roost.app on the host (ad-hoc unless the Roost Local keychain exists).
ssh "$host" "cd \"$dest\" && scripts/bundle.sh --bin-dir \"$binpath\" --build \"$build_n\" 1>&2"
printf 'staged %s:%s/roost\n' "$host" "$binpath"
printf 'staged %s:%s/roostd\n' "$host" "$binpath"
printf 'staged %s:%s/Roost.app\n' "$host" "$binpath"
srcdir="$(ssh "$host" "cd \"$dest\" && pwd")"
printf 'from %s:%s\n' "$host" "$srcdir"
