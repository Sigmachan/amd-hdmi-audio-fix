# amd-hdmi-audio-fix

Fix audio **drift, stutter, and A/V desync** on AMD GPU/iGPU **HDMI/DP audio** under Linux — the "plays, slowly slips out of sync, then jerks back with an audible skip, repeat" failure on RDNA/ATI HDMI codecs.

If your AMD HDMI audio to a TV or monitor sounds fine for a while and then keeps *resyncing with a click*, this is for you.

---

## Symptoms

- Audio gradually falls out of sync with video, then snaps back with a **skip/pop** — on a loop.
- Stutter or crackle that gets **worse when the GPU is idle-ish** (video in a backgrounded tab) and better under sustained GPU load.
- After a track stops, the codec **replays 1–2 s of old buffer**, or loops it.
- Affects the AMD HDMI/DP output specifically (an NVIDIA HDMI output on the same machine is unaffected).

## Root cause

Two independent bugs stack on this hardware path:

1. **GPU clock fluctuation drags the audio clock (Linux 6.18 regression).** The HDMI audio sample-clock on AMD is derived from the GPU's display/memory clock domain. Recent `amdgpu` power management down/up-clocks the GPU under light load, which **shifts the audio clock rate**. PipeWire's clock estimator chases the moving target, accumulates drift, and periodically forces a resync — the audible skip. (Confirmed clean on 6.17.x, regressed on 6.18.x.)
2. **The ATI/RDNA HDMI codec mis-reports DMA position.** The `snd_hda_intel` driver reads playback position from a codec that reports it unreliably, so the position-tracking is wrong even before the clock moves. NVIDIA's HDA codec reports position accurately — which is *why this never happens on NVIDIA*.

The kernel line `snd_hda_intel … GPU sound probed, but not operational: please add a quirk to driver_denylist` is **not** the bug — that's the normal, expected state for an iGPU whose HDMI audio is handled via the `amdgpu` audio component. Don't chase it.

## The fix (four orthogonal layers)

| Layer | What | Why |
|------|------|-----|
| **1. Pin the GPU clock** | `power_dpm_force_performance_level=high` on the AMD card, persisted via `tmpfiles.d` | Removes the moving clock target — the primary fix |
| **2. HDA position mode** | `snd_hda_intel position_fix=…1` (LPIB) + `bdl_pos_adj=…0` on the *AMD* card only | Forces reliable linear-position reporting for the ATI/RDNA codec |
| **3. PipeWire clock lock** | single `allowed-rates=[48000]`, generous quantum slack | No on-the-fly re-clock; the DLL absorbs residual jitter instead of resyncing |
| **4. WirePlumber node** | LPIB-friendly buffer, `htimestamp=false`, `disable-tsched`, never-suspend | `htimestamp` *backfires* on AMD HDMI (PipeWire auto-disables it mid-stream → a skip); IRQ scheduling beats timer scheduling here |

Optional kernel cmdline polish (cuts residual IRQ jitter): `threadirqs`.

## Install

```bash
git clone https://github.com/Sigmachan/amd-hdmi-audio-fix
cd amd-hdmi-audio-fix
./install.sh            # detects your hardware, writes configs, backs up originals
./install.sh --reload   # also apply live now (reload snd_hda_intel + restart PipeWire), no reboot
```

The installer is **idempotent** and **auto-detects** your card layout — it finds which `snd_hda_intel` index is the AMD card vs NVIDIA, derives the correct per-card parameter arrays, locates the AMD DRM node to pin, and discovers the HDMI sink name. Nothing is hard-coded to one machine. Originals are backed up to `~/.local/state/amd-hdmi-audio-fix/`.

## Uninstall

```bash
./uninstall.sh          # restores every original, removes the pin
```

## Requirements

- AMD GPU/iGPU with HDMI/DP audio, PipeWire + WirePlumber, `sudo`.
- Tested on CachyOS (Arch) + linux-tkg 6.18, Ryzen 9 9950X3D RDNA2 iGPU → 4K OLED over HDMI. The detection logic is distro-agnostic.

## Notes

- **Overclocking the GPU does *not* help** — the drift comes from clock *changes*, not the absolute frequency. Pinning is the cure.
- If you have a USB DAC or can route audio off the AMD HDMI path entirely, that sidesteps the codec quirk completely. This repo is for when HDMI is your only option (e.g. a TV).
- The buffer is tuned for stability once the clock is pinned; if you still hear rare skips, raise `periods`/`quantum` in the generated configs.

## License

MIT
