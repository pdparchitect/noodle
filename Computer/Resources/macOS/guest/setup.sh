#!/bin/zsh
# Run once in the macOS base, in Terminal, by ncomputerd's setup going through the base as a person would, with the
# agent, its launch agent and the account's password beside it, fetched over the agent's card:
#   sudo zsh /tmp/noodle/setup.sh
# Puts Noodle's agent in place and starts it at every sign-in, signs the account in by itself, and keeps the
# computer awake, unlocked and on the macOS it has. Every computer copied from the base starts this way.
set -e
here=${0:A:h}
user=${SUDO_USER:-agent}
[[ $EUID -eq 0 ]] || { echo "Run it with sudo: sudo $0"; exit 1; }

install -d -o root -g wheel -m 755 /usr/local/libexec/noodle
install -o root -g wheel -m 755 $here/noodle-agent /usr/local/libexec/noodle/noodle-agent
install -o root -g wheel -m 644 $here/org.noodle.agent.plist /Library/LaunchAgents/org.noodle.agent.plist
# The agent shuts the computer down and restarts it when asked, forced, as Windows' does.
print "$user ALL=(root) NOPASSWD: /sbin/shutdown" > /etc/sudoers.d/noodle-agent
chmod 440 /etc/sudoers.d/noodle-agent
visudo -cf /etc/sudoers.d/noodle-agent >/dev/null

# Signs in by itself, so the agent runs in the account's session from the start.
sysadminctl -autologin set -userName $user -password "$(cat $here/password)"

# TODO: These settings are what keeps a computer usable unattended; a macOS release that renames one would leave
# copies locking their screens or sleeping. Check them on each new macOS.
sudo -u $user sysadminctl -screenLock off -password "$(cat $here/password)" || true
sudo -u $user defaults -currentHost write com.apple.screensaver idleTime 0
pmset -a displaysleep 0 sleep 0 disksleep 0
# TODO: macOS updates itself only in a new base: copies share the base's system volume, and an update in one would
# leave it alone on a newer macOS than its base. Offer updating the base instead.
softwareupdate --schedule off >/dev/null 2>&1 || true
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
# Setup Assistant's follow-up panes would show again in every copy, on what is new hardware to macOS each time.
defaults delete com.apple.loginwindow MiniBuddyLaunch 2>/dev/null || true
sudo -u $user defaults -currentHost delete com.apple.loginwindow MiniBuddyLaunch 2>/dev/null || true
# TODO: Keyboard Setup Assistant opens at the first sign-in, as the virtual keyboard is not one macOS knows; setup
# closes it in the base, a step of its own. Find the preference that marks the keyboard known.

# What is open when a computer shuts down does not open again at its next start, nor what was open in the base in
# every computer made from it: macOS reopens no apps at sign-in, and apps keep no windows when they quit. Finder opens
# its own again whatever these say, so setup closes its windows itself before the base shuts down.
sudo -u $user defaults write com.apple.loginwindow TALLogoutSavesState -bool false
sudo -u $user defaults write com.apple.loginwindow LoginwindowLaunchesRelaunchApps -bool false
sudo -u $user defaults write -g NSQuitAlwaysKeepsWindows -bool false

sudo -u $user launchctl bootstrap gui/$(id -u $user) /Library/LaunchAgents/org.noodle.agent.plist 2>/dev/null || true
rm -f $here/password
echo "Done. Noodle's agent runs."
