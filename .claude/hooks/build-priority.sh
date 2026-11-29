#!/bin/sh
# PreToolUse hook: a shell command that builds or tests Swift code runs at a low scheduling priority,
# as scripts/build-priority.sh runs the scripts' own builds, so agents building at once leave the
# laptop usable. CI runs keep full speed.
# POSIX sh on purpose: it runs on macOS and Linux whatever shells are installed, and the rewritten
# command runs under the user's own login shell ($SHELL), falling back to /bin/sh.
[ -z "${CI:-}" ] || exit 0
command="$(jq -r '.tool_input.command // empty')"
printf '%s\n' "$command" |
  grep -Eq '(^|[^[:alnum:]_-])(swift +(build|test)|xcodebuild)([^[:alnum:]_-]|$)' || exit 0
case "$command" in "nice "*) exit 0 ;; esac
# On Linux, a package's manifest leaves out what only a Mac builds, and a plain build would rewrite its
# Package.resolved without those pins. A package other than the root one keeps the versions it records;
# the root one resolves differently on Linux and cannot.
if [ "$(uname -s)" = Linux ] && printf '%s\n' "$command" | grep -Eq -- '--package-path +"?([^ "]*/)?(Server|Terminal|Push|Shared/[[:alnum:]]+)"?( |$)' &&
   ! printf '%s\n' "$command" | grep -q -- '--force-resolved-versions'; then
  command="$(printf '%s\n' "$command" | sed -E 's/(swift +(build|test))([^[:alnum:]_-]|$)/\1 --force-resolved-versions\3/')"
fi
shell="${SHELL:-/bin/sh}"
[ -x "$shell" ] || shell=/bin/sh
jq -n --arg command "nice -n 15 $shell -c $(jq -rn --arg c "$command" '$c | @sh')" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    updatedInput: {command: $command}
  }
}'
