#!/bin/sh
# Check the release metadata and helpers, then run Lune tests and luau-lsp.
# With a Tern SDK file this runs without the app.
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

fail() {
	echo "check: $1" >&2
	exit 1
}

missing() {
	fail "$1 is missing: $2"
}

command -v lune >/dev/null 2>&1 || missing lune "brew install lune"
[ -x .tools/luau-lsp ] || missing .tools/luau-lsp "see CONTRIBUTING.md"
command -v jq >/dev/null 2>&1 || missing jq "brew install jq"
tclsh=$(command -v tclsh || command -v tclsh8.6) ||
	missing tclsh "brew install tcl-tk@8 and add its bin directory to PATH"

manifest_version=$(sed -n 's/^version = "\([^"]*\)"$/\1/p' plugin.toml)
runtime_version=$(sed -n 's/^return "\([^"]*\)"$/\1/p' lib/version.luau)
[ -n "$manifest_version" ] && [ "$manifest_version" = "$runtime_version" ] ||
	fail "plugin.toml and lib/version.luau must declare the same version"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# Check Tcl source as data. Never load Expect or start the PTY helper in CI.
sh -n scripts/claude-statusline.sh || fail "scripts/claude-statusline.sh has invalid shell syntax"
if ! "$tclsh" <<'TCL'
if {[catch {
    set helper [open "scripts/claude-usage.exp" r]
    set complete [info complete [read $helper]]
    close $helper
}] || !$complete} {
    exit 1
}
exit 0
TCL
then
	fail "scripts/claude-usage.exp is not complete Tcl"
fi

# Exercise the real writer in isolation. The Luau reader uses the same
# expected snapshot; only the writer's wall-clock timestamp is variable.
fixtures=tests/fixtures
mkdir "$T/claude"
snapshot="$T/claude/ai-limits-status.json"
before=$(date +%s)
HOME="$T" CLAUDE_CONFIG_DIR="$T/claude" sh scripts/claude-statusline.sh \
	< "$fixtures/claude-statusline-input.json" > "$T/statusline.stdout" ||
	fail "Claude status line helper failed on synthetic input"
after=$(date +%s)
[ ! -s "$T/statusline.stdout" ] || fail "Claude status line helper printed to stdout"
if ! jq -es --argjson before "$before" --argjson after "$after" \
	--slurpfile expected "$fixtures/claude-statusline-snapshot.json" '
	length == 1 and ($expected | length == 1) and (.[0] |
		(.observed_at | type == "number" and . == floor and . >= $before and . <= $after)
		and (.observed_at = $expected[0].observed_at) == $expected[0])
' "$snapshot" >/dev/null 2>&1; then
	fail "Claude status line snapshot did not match the expected schema and windows"
fi
[ "$(stat -f '%Lp' "$snapshot")" = 600 ] ||
	fail "Claude status line snapshot must have owner-only mode 0600"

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
