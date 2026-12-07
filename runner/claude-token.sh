# Sourced by every routine script, right after it sets ENGINE.
#
# launchd starts a job with only PATH and HOME, and the interactive `claude` sign-in expires
# after about a week. `claude setup-token` makes a sign-in that lasts a year, but only hands
# it over as a token, and `claude -p` reads it from CLAUDE_CODE_OAUTH_TOKEN. That one value
# is exported here from `.env` at the helm root, so every headless run a routine starts, its
# alerts' fix sessions included, uses it. Nothing else in `.env` is exported, a value already
# in the environment wins, and with no token the stored sign-in is used as before. The value
# is never printed.
if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ] && [ -f "$ENGINE/.env" ]; then
	_token=$(sed -n 's/^[[:space:]]*CLAUDE_CODE_OAUTH_TOKEN[[:space:]]*=[[:space:]]*//p' "$ENGINE/.env" | tail -n 1 | tr -d "\"'[:space:]")
	[ -n "$_token" ] && export CLAUDE_CODE_OAUTH_TOKEN="$_token"
	unset _token
fi
