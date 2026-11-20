#!/bin/sh
# Every check, from any directory: the Lune tests, then luau-lsp over the
# plugin sources against the Tern API types of the installed Tern. The types
# go to a temporary directory, so the linked package is never rewritten.
# Any luau-lsp diagnostic fails the check, lint warnings included.
set -eu

cd "$(dirname "$0")/.."

missing() {
	echo "check: $1 is missing: $2" >&2
	exit 1
}

command -v lune >/dev/null 2>&1 || missing lune "brew install lune"
command -v tern >/dev/null 2>&1 || missing tern "install Tern 0.9.29 or later"
[ -x .tools/luau-lsp ] || missing .tools/luau-lsp "see README.md, Development"

lune run tests/run

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
tern plugin types "$T" >/dev/null

# shellcheck disable=SC2046 # lib paths have no spaces
if ! out=$(.tools/luau-lsp analyze --platform=standard --definitions=@tern="$T/tern.d.luau" \
	host.luau window.luau $(find lib -name '*.luau' | sort) 2>&1); then
	printf '%s\n' "$out" >&2
	echo "check: luau-lsp found errors" >&2
	exit 1
fi
diagnostics=$(printf '%s\n' "$out" | grep -v '^\[INFO\]' || true)
if [ -n "$diagnostics" ]; then
	printf '%s\n' "$diagnostics" >&2
	echo "check: luau-lsp reported diagnostics" >&2
	exit 1
fi
echo "check: ok"
