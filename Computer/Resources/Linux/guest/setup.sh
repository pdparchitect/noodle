#!/bin/sh
# Run once in the Ubuntu base, as root, by cloud-init, from the disc ncomputerd gives the base's first start, with the
# agent and its unit beside it, once the desktop is installed:
#   sh /run/noodle/setup.sh
# Puts Noodle's agent in place and starts it in the account's desktop session, signs the account in by itself, and
# keeps the computer awake and unlocked. cloud-init restarts it into the desktop afterwards, where the agent says hello.
# Every computer copied from the base starts this way.
set -eu
here=$(dirname "$0")
user=agent

# The desktop cloud-init was to install; without it there is nothing to set up.
dpkg -s ubuntu-desktop-minimal >/dev/null

install -d -m 755 /usr/local/libexec/noodle
install -m 755 "$here/noodle-agent" /usr/local/libexec/noodle/noodle-agent
install -m 644 "$here/noodle-agent.service" /etc/systemd/user/noodle-agent.service
systemctl --global enable noodle-agent.service
# The agent's port, which only root opens otherwise.
echo 'SUBSYSTEM=="virtio-ports", ATTR{name}=="org.noodle.agent", OWNER="'"$user"'", MODE="0600"' > /etc/udev/rules.d/90-noodle-agent.rules
# The disc each computer is given its name on stays in, for cloud-init, but out of the desktop's dock and file manager.
echo 'SUBSYSTEM=="block", ENV{ID_FS_LABEL}=="cidata", ENV{UDISKS_IGNORE}="1"' > /etc/udev/rules.d/90-noodle-seed.rules

# Signs in by itself, so the agent runs in the account's session from the start, with nothing to go through first.
systemctl set-default graphical.target
cat > /etc/gdm3/custom.conf <<EOF
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=$user
EOF
install -d -o "$user" -g "$user" -m 755 "/home/$user/.config"
echo yes > "/home/$user/.config/gnome-initial-setup-done"
chown "$user:$user" "/home/$user/.config/gnome-initial-setup-done"

# The desktop's NetworkManager runs the network, as in Ubuntu's own desktop, so the server's systemd-networkd, which
# then manages nothing, does not hold every start for two minutes waiting for it.
systemctl disable systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service

# Never locks, blanks or sleeps: nobody is at its screen to wake it.
mkdir -p /etc/dconf/profile /etc/dconf/db/local.d
printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user
cat > /etc/dconf/db/local.d/00-noodle <<EOF
[org/gnome/desktop/session]
idle-delay=uint32 0

[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/desktop/lockdown]
disable-lock-screen=true

[org/gnome/settings-daemon/plugins/power]
sleep-inactive-ac-type='nothing'
sleep-inactive-battery-type='nothing'

[com/ubuntu/update-notifier]
no-show-notifications=true
hide-reboot-notification=true
show-apport-crashes=false
EOF
dconf update

# Updates are the account's to run: nothing installs them behind its back, holding the package manager while a bot
# wants it, or asks about them on the desktop, which the notices above keep quiet; removing the notifier would take
# the desktop's own package with it.
cat > /etc/apt/apt.conf.d/99noodle <<EOF
APT::Periodic::Update-Package-Lists "0";
APT::Periodic::Unattended-Upgrade "0";
EOF
systemctl disable apt-daily.timer apt-daily-upgrade.timer
snap refresh --hold || true

echo "Done. Noodle's agent runs at the next sign-in."
