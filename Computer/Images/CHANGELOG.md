# Noodle Computer images

## [Unreleased]

## [0.5.3] - 2026-12-27

### Fixed

- Right-clicking in a Desktop computer's live view right-clicks in the desktop, opening its context menus.

## [0.5.2] - 2026-12-16

### Changed

- The terminal welcome in Shell and Desktop shows a product's own artwork when an image built on them comes with one, as Pion's images do. Noodle Computer's welcome looks as before.
- Desktop built on Kali, as Rook's is, gets its packages from kali.download, Kali's own CDN, so installing works behind a Rook Mission's gateway. The Ubuntu Desktop is unchanged.

## [0.5.1] - 2026-11-25

### Fixed

- Desktop no longer leaves `~/.local` owned by root, which stopped tools from creating folders in it; computers that have it are repaired the next time they start.

## [0.5.0] - 2026-11-24

### Changed

- Desktop starts Chromium without a window, so agents can attach to it at once; opening Browser shows a window from the same running browser.

## [0.4.2] - 2026-10-10

### Fixed

- Start Desktop again after its computer was stopped while starting, instead of failing with “usermod: cannot lock /etc/passwd; try again later.”
- Keep the desktop running when Control-C is pressed in it. The keys also reached the hidden text console, which stopped the display server.

## [0.4.1] - 2026-09-29

### Fixed

- Start Desktop after an image update when the kept disk has an older group list, instead of failing with “chgrp: invalid group: 'input'”.

## [0.4.0] - 2026-09-29

### Changed

- Draw the desktop with Xorg on the computer's virtual GPU, shown natively by Noodle Computer, and remove KasmVNC, its web client and the desktop password. Nothing on the desktop listens on the network.

## [0.3.0] - 2026-09-14

### Changed

- Build Desktop directly from pinned Ubuntu and Node images, with repository-owned desktop configuration and verified KasmVNC/Cortile downloads. Remove the Launcher base image and control bridge dependency.
- Provide authenticated startup, configurable session defaults, overlay hooks, workspace seeds, and a working derivative example for downstream images.

### Fixed

- Match Chromium’s frame to the dark desktop theme, align its rounded corners with the compositor, and keep maximized/fullscreen corners square. Cover the browser frame in rendered-pixel checks for focus changes and resizing.

## [0.2.0] - 2026-09-14

### Added

- Bundle Puppeteer for scripts that attach to the visible desktop Chromium session, with a persistent shared profile, preserved existing desktop logins, and a guest-loopback debugging port. Open Browser with the desktop and reuse its account/profile from root terminals.

### Changed

- Default both images to the non-root `agent` account with passwordless sudo and writable home/workspace directories.

- Shorten the image build, customization, and publishing guide.

## [0.1.4] - 2026-09-10

- Replace the default desktop wallpaper with a widescreen, paper-textured landscape in cream, teal and orange.

- Use bold text in the terminal welcome banner with the terminal's default color, removing the cream and blue styling.
- Change the terminal welcome tagline to “Your own agentic workspace.”

## [0.1.3] - 2026-09-10

- Derive release tags automatically from Images/VERSION after all selected builds pass, publish the exact tested images, and verify public versioned/latest digests before releasing Computer.

- Round desktop window corners to match the top panel, keeping maximized and fullscreen windows flush with the screen edges.
- Publish `:latest` tags for both tested images after their versioned uploads, with serialized publication runs. New computers can receive image fixes independently of app releases.
- Populate the initially missing Desktop and Shell `:latest` tags with the published 0.1.2 images, fixing registry 404 errors during computer creation.

## [0.1.2] - 2026-09-10

- Interactive terminals in both images welcome users with the approved Noodle ASCII logo in cream and cobalt, including standalone shell mode and desktop Bash. Non-interactive commands stay quiet; plain terminals and `NO_COLOR` use uncoloured text, and `NOODLE_BANNER=0` disables the welcome.

- Anchor the remote desktop canvas to the top-left instead of auto-centering it, avoiding a dark top strip at odd viewport sizes.

- Restore the desktop's black terminal with its standard dark palette, use a black focused-window border, and round the top panel corners while retaining the cream/cobalt wallpaper.

## [0.1.1] - 2026-09-10

- Publish under explicit product names: `noodle-computer-shell-image` and `noodle-computer-desktop-image`, avoiding ambiguity with the main Noodle app.
- Supersedes the ambiguous initial package names, which are removed before the first app release; no compatibility aliases are maintained.

## [0.1.0] - 2026-09-10

- Initial ARM64 Shell and Desktop images, built from repository-owned Dockerfiles with pinned upstream bases.
- Desktop includes a lighter cream/cobalt wallpaper and a readable terminal palette.
- Builds validate both image contracts and actual desktop wallpaper rendering before publishing versioned GHCR images.
- Image versions are independent of app releases. Existing computer disks are never automatically replaced.
