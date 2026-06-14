#!/usr/bin/env bash
# amd-hdmi-audio-fix — fix AMD HDMI/DP audio drift/skip/desync on Linux.
# Auto-detects hardware; idempotent; backs up originals. See README for the why.
set -euo pipefail

RELOAD=0; [[ "${1:-}" == "--reload" ]] && RELOAD=1
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/amd-hdmi-audio-fix"
mkdir -p "$STATE"
say(){ printf '\033[1;35m::\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m!!\033[0m %s\n' "$*"; }
backup(){ [[ -e "$1" && ! -e "$STATE/$(basename "$1").orig" ]] && sudo cp -a "$1" "$STATE/$(basename "$1").orig" || true; }

# ---------------------------------------------------------------------------
# 1. Detect snd_hda_intel cards in module-index order (PCI enumeration order),
#    classify AMD (0x1002) vs other, and build per-card parameter arrays.
# ---------------------------------------------------------------------------
mapfile -t HDA < <(ls -d /sys/bus/pci/drivers/snd_hda_intel/0000:* 2>/dev/null | sort)
[[ ${#HDA[@]} -eq 0 ]] && { warn "no snd_hda_intel devices bound — nothing to do"; exit 1; }

BDL=(); POS=(); AMD_AUDIO_BDF=""
for dev in "${HDA[@]}"; do
  bdf=$(basename "$dev"); vendor=$(cat "$dev/vendor")
  if [[ "$vendor" == "0x1002" ]]; then          # AMD/ATI
    BDL+=("0"); POS+=("1"); AMD_AUDIO_BDF="$bdf"  # bdl_pos_adj=0, position_fix=1 (LPIB)
  else                                            # NVIDIA / Intel / other = leave auto
    BDL+=("-1"); POS+=("-1")
  fi
done
[[ -z "$AMD_AUDIO_BDF" ]] && { warn "no AMD HDA codec found — this fix is AMD-specific"; exit 1; }
BDL_STR=$(IFS=,; echo "${BDL[*]}"); POS_STR=$(IFS=,; echo "${POS[*]}")
say "AMD HDA at $AMD_AUDIO_BDF  ->  bdl_pos_adj=$BDL_STR  position_fix=$POS_STR"

MODCONF=/etc/modprobe.d/snd-hda-intel-amd-fix.conf
backup "$MODCONF"
sudo tee "$MODCONF" >/dev/null <<EOF
# amd-hdmi-audio-fix: AMD ATI/RDNA HDMI codec mis-reports DMA position -> A/V drift.
# Force LPIB position reporting (position_fix=1) + bdl_pos_adj=0 on the AMD card only.
options snd_hda_intel power_save=0 power_save_controller=N bdl_pos_adj=$BDL_STR position_fix=$POS_STR
EOF

# ---------------------------------------------------------------------------
# 2. Pin the AMD GPU clock high (audio clock derives from the GPU clock domain).
#    The audio function is .1; its GPU sibling is .0 on the same PCI slot.
# ---------------------------------------------------------------------------
GPU_BDF="${AMD_AUDIO_BDF%.*}.0"
PIN_PATH=""
for c in /sys/class/drm/card*/device; do
  [[ "$(basename "$(readlink -f "$c")")" == "$GPU_BDF" ]] && PIN_PATH="$c" && break
done
if [[ -n "$PIN_PATH" && -e "$PIN_PATH/power_dpm_force_performance_level" ]]; then
  say "pinning GPU clock high: $GPU_BDF"
  echo high | sudo tee "$PIN_PATH/power_dpm_force_performance_level" >/dev/null
  echo "w /sys/bus/pci/devices/$GPU_BDF/power_dpm_force_performance_level - - - - high" \
    | sudo tee /etc/tmpfiles.d/amd-igpu-audioclock.conf >/dev/null   # persist across reboots
else
  warn "could not find DRM power node for $GPU_BDF — skipping clock pin (less effective)"
fi

# ---------------------------------------------------------------------------
# 3 + 4. PipeWire clock lock + WirePlumber node tuning (user-level configs).
# ---------------------------------------------------------------------------
PW_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/pipewire/pipewire.conf.d"
WP_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/wireplumber/wireplumber.conf.d"
mkdir -p "$PW_DIR" "$WP_DIR"
SINK_PREFIX="alsa_output.pci-$(echo "$AMD_AUDIO_BDF" | sed 's/:/_/g')"

cat > "$PW_DIR/51-amd-hdmi-clock.conf" <<EOF
# amd-hdmi-audio-fix: single rate (no on-the-fly re-clock) + quantum slack so the
# clock DLL absorbs residual jitter instead of forcing a resync skip.
context.properties = {
    default.clock.rate          = 48000
    default.clock.allowed-rates = [ 48000 ]
    default.clock.quantum       = 512
    default.clock.min-quantum   = 512
    default.clock.max-quantum   = 2048
}
EOF

cat > "$WP_DIR/51-amd-hdmi-stable.conf" <<EOF
# amd-hdmi-audio-fix: LPIB-friendly buffer; htimestamp=false (it BACKFIRES on AMD
# HDMI — PipeWire auto-disables it mid-stream = a skip); IRQ sched over timer sched;
# never suspend the node (avoids re-train transient).
monitor.alsa.rules = [
  {
    matches = [ { node.name = "~${SINK_PREFIX}\\..*" } ]
    actions = {
      update-props = {
        api.alsa.period-size            = 512
        api.alsa.periods                = 3
        api.alsa.headroom               = 1024
        api.alsa.htimestamp             = false
        api.alsa.disable-tsched         = true
        session.suspend-timeout-seconds = 0
        node.latency                    = "512/48000"
      }
    }
  }
]
EOF
say "wrote PipeWire + WirePlumber configs (sink: ${SINK_PREFIX}.*)"

# ---------------------------------------------------------------------------
# Apply
# ---------------------------------------------------------------------------
if [[ $RELOAD -eq 1 ]]; then
  say "applying live (no reboot)…"
  systemctl --user stop wireplumber pipewire-pulse pipewire pipewire.socket pipewire-pulse.socket 2>/dev/null || true
  sleep 1; fuser -k /dev/snd/* 2>/dev/null || true; sleep 1
  if sudo modprobe -r snd_hda_intel 2>/dev/null; then sudo modprobe snd_hda_intel
  else warn "snd_hda_intel busy — module params apply on next reboot"; fi
  systemctl --user start pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber 2>/dev/null || true
  say "done — test a long talking-head video; the drift/skip should be gone."
else
  say "installed. run './install.sh --reload' to apply now, or reboot."
fi

echo
say "optional kernel cmdline polish (cuts residual IRQ jitter): add 'threadirqs'"
say "  systemd-boot: append to options= in /boot/loader/entries/<your-entry>.conf"
say "backups in: $STATE   |   uninstall with ./uninstall.sh"
