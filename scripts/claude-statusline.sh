#!/bin/sh
# Run as a Claude Code statusLine command: sh /path/to/claude-statusline.sh
# Add -- followed by the existing status line command to keep its output.
if [ "${1:-}" = "--" ] && [ "$#" -gt 1 ]; then
	shift
	# Keep the entire input in memory. The sentinel preserves trailing newlines.
	input=$(cat && printf '.') || exit 1
	input=${input%.}
	printf '%s' "$input" | /bin/sh "$0" || :
	printf '%s' "$input" | "$@"
	exit $?
fi

# Claude prints stdout in its UI. Suppress errors too: they can contain input or paths.
exec 2>/dev/null

if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
	directory=$CLAUDE_CONFIG_DIR
elif [ -n "${HOME:-}" ]; then
	directory=$HOME/.claude
else
	exit 0
fi
case "$directory" in
	/*) ;;
	*) directory=./$directory ;;
esac
[ -d "$directory" ] || exit 0

# Accept one JSON input, and keep only the two documented subscription windows.
snapshot=$(jq -cs '
	def valid_percent: type == "number" and . >= 0 and . <= 100;
	def valid_epoch: type == "number" and . >= 0 and . < 253402300800 and . == floor;
	def window($key):
		if has($key) then
			.[$key]
			| if type == "object" and (.used_percentage | valid_percent) and (.resets_at | valid_epoch) then
				{($key): {used_percentage, resets_at}}
			else error("bad-window") end
		else {} end;

	select(length == 1) | .[0] | select(type == "object")
	| .rate_limits | select(type == "object")
	| {schema: 1, observed_at: (now | floor)} + window("five_hour") + window("seven_day")
') || exit 1
[ -n "$snapshot" ] || exit 0

destination=${directory%/}/ai-limits-status.json
[ ! -d "$destination" ] || exit 1
umask 077
temporary=$(mktemp "${directory%/}/.ai-limits-status.XXXXXX") || exit 1
trap 'rm -f "$temporary"' EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$snapshot" >"$temporary" || exit 1
mv -f "$temporary" "$destination" || exit 1
trap - EXIT HUP INT TERM
