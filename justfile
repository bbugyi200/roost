set shell := ["bash", "-eu", "-o", "pipefail", "-c"]

# List available development recipes.
default:
    @just --list

# Check Swift formatting without changing files.
fmt:
    swift format lint --strict --recursive Sources Tests Package.swift

# Apply Swift formatting.
format:
    swift format --recursive --in-place Sources Tests Package.swift

# Build all targets for this platform.
build:
    swift build

# Run the test suite.
test:
    swift test --no-parallel

# Run the canonical formatting, build, and test gate.
check: fmt build test

# Run roost with the given arguments.
run *args:
    swift run roost -- {{ args }}

# Run the CLI against a FakeDaemon scenario on a temporary socket.
demo scenario *args:
    #!/usr/bin/env bash
    set -euo pipefail
    swift build
    sock="$(mktemp -u /tmp/roost-demo.XXXXXX.sock)"
    .build/debug/roost-fakedaemon --socket "$sock" --scenario "{{ scenario }}" &
    pid=$!
    cleanup() { kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; rm -f "$sock"; }
    trap cleanup EXIT
    for _ in $(seq 1 50); do
        if [[ -S "$sock" ]]; then
            break
        fi
        sleep 0.1
    done
    if [[ ! -S "$sock" ]]; then
        echo "roost-fakedaemon did not create $sock" >&2
        exit 1
    fi
    extra=({{ args }})
    if [[ ${#extra[@]} -eq 0 ]]; then
        extra=(status)
    fi
    ROOST_SOCKET="$sock" .build/debug/roost "${extra[@]}"

# Stage this revision on HOST and build it in release mode there.
remote-build host:
    scripts/remote.sh build {{ host }}

# Remove Swift build artifacts.
clean:
    swift package clean
