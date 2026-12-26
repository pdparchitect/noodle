# Contributing

The best way to contribute to Noodle is to open an issue. Bug reports, ideas and
documentation improvements are all welcome. For practical reasons we don't accept
external pull requests, and any that are opened will be closed. We make the changes
ourselves and credit you for your part in them.
Please follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Report an issue

Choose a bug report or feature request from the
[issue forms](https://github.com/pdparchitect/noodle/issues/new/choose).
Bug reports need app and macOS versions, steps to reproduce, and expected and
actual behavior. For agent problems, include the harness and its version.
For visual bugs, attach a screenshot of the current problem, or explain why you
cannot capture it; include an earlier working screenshot if available. Feature
requests should explain the problem and desired outcome, with current screenshots
and proposed mockups where relevant. Remove credentials and personal data from
logs and screenshots.

If you already know the cause or have a fix in mind, describe it in the issue. A
short code snippet or a link to a branch in your fork helps too.

## How you are credited

When your issue leads to a change, we add you as a co-author of the commit with a
`Co-authored-by` line linked to your GitHub account. Once the commit is on the main
branch, GitHub counts it as your contribution and can list you among the repository's
contributors. We use your GitHub no-reply address, so your email stays private. If you
would rather not be credited, say so in the issue.

## Where help is most valuable

- Voice calls with any bot whose harness supports realtime voice, not only Codex, with a native fallback on this Mac for the rest.
- Better local AI with Apple Intelligence.
- Animated avatars.
- Bug fixes and performance.

## Visual changes

This section is for maintainers. Pull requests that change the interface must
include **before and after screenshots** in the PR description before they are ready for review. This
includes layout, spacing, typography, colors, icons, and new screens in Noodle,
its companion apps, or the website.

- Capture the same scenario with matching window size, appearance, and sample
  content. Include enough surrounding interface to make the change understandable.
- Label the before screenshot with its version or commit; take the after
  screenshot from the PR build. Label relevant macOS versions and UI states.
- Show the states affected by the change, such as light/dark appearance,
  default/custom conversation backgrounds, or single-line/multiline input.
- For a new screen, show the previous workflow. If there is no prior equivalent,
  explain that under **Before**; an **After** screenshot is still required.
- Add a short recording for animation or interaction changes alongside the
  screenshots. Remove credentials and personal data from all captures.

For changes with no visual effect, select **No visual changes** in the PR template.
Maintainers should request missing visual evidence before approving a visual PR.

See [releases](docs/releases.md) for versioning and publishing.

## License

Noodle is released under the [Functional Source License](LICENSE). By contributing, including
code or text you put in an issue, you agree that your contribution is licensed under the Apache
License 2.0, so it can be released with Noodle under its current and future licences.
`Enterprise/` and `Incubator/` have their own contribution terms;
see [ENTERPRISE.md](ENTERPRISE.md) and each tool's CONTRIBUTING.md.
