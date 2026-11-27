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
    swift test

# Run the canonical formatting, build, and test gate.
check: fmt build test

# Run roost with the given arguments.
run *args:
    swift run roost -- {{ args }}

# Stage this revision on HOST and build it in release mode there.
remote-build host:
    scripts/remote.sh build {{ host }}

# Remove Swift build artifacts.
clean:
    swift package clean
