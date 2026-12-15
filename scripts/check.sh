#!/bin/sh
# Run the Lune tests and luau-lsp. A supplied Tern SDK file lets CI run
# without the app; otherwise use the installed Tern's definitions.
set -eu

if [ "$#" -gt 1 ]; then
	echo "usage: scripts/check.sh [tern.d.luau]" >&2
	exit 2
fi
types=${1:-}
case "$types" in
	""|/*) ;;
	*) types="$PWD/$types" ;;
esac
cd "$(dirname "$0")/.."

missing() {
	echo "check: $1 is missing: $2" >&2
	exit 1
}

command -v lune >/dev/null 2>&1 || missing lune "brew install lune"
[ -x .tools/luau-lsp ] || missing .tools/luau-lsp "see README.md, Development"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
if [ -z "$types" ]; then
	command -v tern >/dev/null 2>&1 || missing tern "install Tern or pass a Tern SDK definitions file"
	tern plugin types "$T" >/dev/null
	types="$T/tern.d.luau"
fi
[ -s "$types" ] && [ -r "$types" ] || missing "Tern API types" "pass a readable, nonempty tern.d.luau"

# Tern 0.9.56 and the public SDK pin name both the PaneUI binding payload
# and the window lifecycle payload PaneEvent. Rename only the binding type
# and its PaneUI references, and only in the temporary copy.
if ! awk '
	FNR == NR {
		if ($0 == "export type PaneEvent = {") events++
		next
	}
	events == 2 && bound && $0 == "export type PaneEvent = {" {
		sub(/PaneEvent/, "BoundPaneEvent")
		renamed = 1
	}
	events == 2 && /ui:PaneUI/ { gsub(/ev:PaneEvent/, "ev:BoundPaneEvent") }
	{
		bound = ($0 == "--- A bound event as a pane program and its service hear it.")
		print
	}
	END { if (events == 2 && !renamed) exit 1 }
' "$types" "$types" > "$T/tern-check.d.luau"; then
	echo "check: could not normalize the Tern SDK's duplicate PaneEvent" >&2
	exit 1
fi

lune run tests/run

# shellcheck disable=SC2046 # lib paths have no spaces
if ! out=$(.tools/luau-lsp analyze --platform=standard --definitions=@tern="$T/tern-check.d.luau" \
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
