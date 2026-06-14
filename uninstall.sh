#!/usr/bin/env bash
# amd-hdmi-audio-fix — revert everything install.sh did.
set -euo pipefail
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/amd-hdmi-audio-fix"
say(){ printf '\033[1;35m::\033[0m %s\n' "$*"; }

restore(){ # restore() <target>
  if [[ -e "$STATE/$(basename "$1").orig" ]]; then sudo cp -a "$STATE/$(basename "$1").orig" "$1"; say "restored $1"
  else sudo rm -f "$1"; say "removed $1"; fi
}

restore /etc/modprobe.d/snd-hda-intel-amd-fix.conf
sudo rm -f /etc/tmpfiles.d/amd-igpu-audioclock.conf && say "removed tmpfiles clock pin"
# unpin GPU clock (back to auto)
for c in /sys/class/drm/card*/device/power_dpm_force_performance_level; do
  [[ -e "$c" ]] && echo auto | sudo tee "$c" >/dev/null 2>&1 || true
done
say "GPU clock back to auto"

PW="${XDG_CONFIG_HOME:-$HOME/.config}/pipewire/pipewire.conf.d/51-amd-hdmi-clock.conf"
WP="${XDG_CONFIG_HOME:-$HOME/.config}/wireplumber/wireplumber.conf.d/51-amd-hdmi-stable.conf"
rm -f "$PW" "$WP" && say "removed PipeWire + WirePlumber configs"

systemctl --user restart pipewire pipewire-pulse wireplumber 2>/dev/null || true
say "reverted. (snd_hda_intel module params reset on next reboot, or run: sudo modprobe -r snd_hda_intel && sudo modprobe snd_hda_intel)"
say "note: 'threadirqs' kernel cmdline, if you added it, must be removed by hand."
