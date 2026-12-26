# Concurrent edits

Assume that multiple AI agents are editing this project. Don't get surprised.

# Release notes

Keep `CHANGELOG.md` current as part of every user-visible change. Add a concise entry under the appropriate heading in **Unreleased** in the same change; do not wait for release preparation to reconstruct it later.

No changelog entries for `website/` changes; they would trigger rebuilds.

Do not publish a release unless the user explicitly asks.

# Crediting people

External pull requests are closed; people contribute through issues. When a commit comes from an issue opened by someone outside the project, end its message with `Co-authored-by: Name <ID+username@users.noreply.github.com>` for that person, unless they asked not to be credited. Get the numeric ID with `gh api users/USERNAME --jq .id`. Never use their real email address. Keep the line when squashing or merging.

# Documentation

READMEs and `docs/` are for people using the apps. Code is documented only in its own comments; follow the `no-code-docs` skill.

# Hard Rules

Over-engineering is a hard no. Use the simplest existing pattern; do not add unnecessary abstractions, indirection or file splits.

## Software installation requires explicit user permission

Never install software or download a third-party tool, script, or executable to run it without the user's explicit permission for that software on the intended machine. This applies to local and remote machines, VMs, and containers, including user-local and temporary installs. Before proceeding, tell the user what you need, where it comes from, where it will run, and why. Wait for their approval.

## One business logic

This rule cannot be broken. Noodle is one coherent system: each piece of business logic exists once, in shared code, and every product and host uses that one implementation. Never fork it into a copy per app, platform or host.

- Before writing behaviour, find where it already exists: NoodleCore, NoodleRuntime, HubCore, the Computer Core and Bridge packages, and the Mac's apps, Hub and Agent Host. Use it as it is.
- If it lives in code only one platform builds, move it into shared code and have both sides use it. Do not write a second version.
- If the existing logic is wrong or weak, fix it once, in the shared code, for every host. Never fix one copy and leave the others.
- A host keeps only what truly differs: its window or command line, its sandbox, where it stores files, its operating system calls. Each is a thin layer over the shared logic.
- A fix or a feature for one host that leaves another on different logic is not finished.
- If sharing is impossible right now, stop and say why, and file a ticket to fold it, before writing anything.

# Products and their hosts

A product is a role, and each platform hosts it its own way. Noodle Hub is the menu bar app on a Mac and noodled (Noodle Server, "the Hub without its window") elsewhere; both are hosts of `HubCore`. Noodle Computer is the app on a Mac and `ncomputerd` on Linux; any Browser or Applet off the Mac would follow as `nbrowserd` or `nappletd`. Each is its own download. On Linux the daemon is always the product, and any interface is a client of it. Computer's staged plan for sharing code between the Mac and Linux is in `Computer/AGENTS.md`. Agents working on any operating system follow it until it is finished, when this sentence goes too.

