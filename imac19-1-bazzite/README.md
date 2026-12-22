# Speakers on a 2019 27" iMac (iMac19,1) under Bazzite

Notes, patches and scripts for getting the internal speakers of a 2019 Retina 5K iMac
working on Bazzite (Fedora Atomic, immutable `rpm-ostree`), and making them sound decent.

This is a fork of [davidjo/snd_hda_macbookpro](https://github.com/davidjo/snd_hda_macbookpro),
the out-of-tree driver for Apple's Cirrus CS8409 audio codec. All the real driver work is
David Jo's. This branch only adds what was needed to build and use it on this machine.

**Status:** worked out on one iMac19,1 (3 GHz i5, Radeon Pro 570X, no T2 chip) running
kernel `7.3.9-ogc1.1.fc45.x86_64`. Nothing here has been tested on any other model or
kernel. Use it at your own risk, and read the tweeter warning below before editing the EQ script.

## Why the speakers are silent without this

The stock kernel's CS8409 driver has no Apple initialisation for the codec and its four
speaker amplifiers, so the card appears but nothing plays. The out-of-tree driver adds that
(it runs its Apple path for codec subsystem IDs such as `0x106b1000`, which is this iMac's).

The iMac has four speaker drivers (left and right tweeter, left and right woofer) fed by
TAS5764L amplifiers. The driver exposes them as four hardware channels:

| Channel | PipeWire name | Driver |
|---|---|---|
| 0 | `AUX0` | left tweeter |
| 1 | `AUX1` | right tweeter |
| 2 | `AUX2` | left woofer |
| 3 | `AUX3` | right woofer |

A plain stereo stream is simply duplicated onto the second pair, so every driver gets the
full-range signal. That sounds thin and harsh, and there is no hardware volume control on
`hw:0,0`. The script in this directory fixes that with a crossover and EQ in PipeWire.

## What this branch adds

1. **`Build against kernels where hda_codec jacktbl is a linked list`** (commit on this
   branch). Linux 7.3 changed `struct hda_codec`'s jack table to a linked list, which breaks
   the upstream build. This uses the list-based code from upstream pull request #250
   (`patch_cirrus/cirrus_apple.h`) and a Makefile change that detects the new layout by
   looking for `jacktbl_last` in the kernel headers, rather than comparing version numbers.
2. **`imac19-1-bazzite/build.sh`**: builds the module for the running kernel from this
   checkout. It installs nothing and needs no root.
3. **`imac19-1-bazzite/make-imac-speakers.sh`**: generates a PipeWire filter-chain config
   (crossover, EQ, per-driver trims, layout options).
4. **`imac19-1-bazzite/persist/`**: `cs8409-ctl` and helpers to load the patched module at boot, rebuild it
   after kernel updates, and re-apply the audio settings at login (see "Making it permanent").
5. **`imac19-1-bazzite/experiments/cs8409-swap-tweeter-slots.patch`**: the diagnostic patch
   described under "The left tweeter" below. You do not need it.

## 1. Build

On Bazzite you need the matching kernel headers and a few tools:

```bash
rpm-ostree status                      # note the kernel version
uname -r
# kernel-devel for the running kernel must be installed (layered or already present)
brew install gpatch                    # if `patch` is missing
git clone -b imac19-1-bazzite https://github.com/hd0001/snd_hda_macbookpro
cd snd_hda_macbookpro
bash imac19-1-bazzite/build.sh
```

The script downloads the matching mainline kernel's `sound/hda` source (cached in
`~/.cache/cs8409`), applies the driver's own patches, and builds
`build/hda/codecs/cirrus/snd-hda-codec-cs8409.ko`. It prints the module's `vermagic`;
it must match `uname -r`.

If the build fails with errors about `jacktbl`, the kernel headers differ from what the
Makefile detection expects: please open an issue with the kernel version and error.

## 2. Load it by hand (until you do the permanent install below)

Reloading `snd_hda_intel` resets the audio controller, and that **loses the Apple subsystem ID
the firmware sets at power-on** (the codec reverts to `0x10138409` and no card appears until
the next boot). So swap only the codec driver and leave the controller alone.

Stop everything using the sound card, replace the codec driver, then restart audio:

```bash
KO=$PWD/build/hda/codecs/cirrus/snd-hda-codec-cs8409.ko

systemctl --user stop pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber
sudo fuser -v /dev/snd/*               # must print nothing
echo hdaudioC0D0 | sudo tee /sys/bus/hdaudio/drivers/snd_hda_codec_cs8409/unbind
sudo rmmod snd_hda_codec_cs8409
sudo insmod "$KO"
systemctl --user start pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber

grep -E 'Vendor Id|Subsystem Id' /proc/asound/card0/codec#0   # Subsystem Id should be 0x106b1000
aplay -l                                                      # card 0 should show CS8409/CS42L83 Analog
```

Adjust the unit names if your setup differs. Check `dmesg | tail` for I²C or amplifier errors.

The manual swap does not survive a reboot. For the permanent version, see "Making it permanent"
below, which loads the patched module at boot by itself.

## Making it permanent (boot, kernel updates, login)

`persist/cs8409-ctl` is one tool for all of this. Run it as your normal user (it asks for sudo
for the few steps that need root), from a checkout you intend to keep (not Downloads):

```bash
bash imac19-1-bazzite/persist/cs8409-ctl build      # build for the running kernel
bash imac19-1-bazzite/persist/cs8409-ctl install    # install module, boot hook, login service
bash imac19-1-bazzite/persist/cs8409-ctl swap       # use it now, without rebooting
bash imac19-1-bazzite/persist/cs8409-ctl status     # check everything
```

What `install` sets up:

- **The module**, copied to `/etc/cs8409/<kernel version>/` (a separate copy per kernel).
- **A modprobe hook**, `/etc/modprobe.d/cs8409-apple.conf` with `install snd_hda_codec_cs8409 /etc/cs8409/cs8409-load`.
  When the kernel asks for the stock Cirrus codec driver, `cs8409-load` loads the patched module for the running
  kernel instead. If there isn't one, its vermagic is wrong or loading fails, it loads the stock driver, so a
  kernel update can't leave the machine without a codec driver (the speakers are just silent). Look at
  `journalctl -t cs8409-load -b` to see what it did.
- **An early load**, `/etc/modules-load.d/cs8409.conf`, so the patched driver is in memory long before the codec
  is probed.
- **Why `/etc`:** on Bazzite `/usr/local` and `/var` are not mounted yet when the kernel first asks for the codec
  driver. With the hook under `/usr/local` that first request fails, the kernel falls back to the generic HDA
  driver, and a module that loads a moment later can no longer take the codec: the generic driver stays bound
  (`aplay -l` shows "Generic Analog", silent speakers). On this kernel neither `bind`, a module reload nor
  `echo 1 > /sys/class/sound/hwC0D0/reconfig` hands the codec back; only a reboot does. So the driver has to be
  loadable from the very start of boot.
- **A login service**, `cs8409-audio.service` (a systemd user unit), which at every login re-applies the Pro Audio
  profile, sets the hardware `PCM` control to 99% and the Pro sink to full volume, and makes `imac_speakers` the
  default sink. It never changes the `imac_speakers` volume.
- SELinux: the module is labelled `modules_object_t` and the hook `bin_t` so `modprobe` and `systemd-modules-load` may use them. If the hook ever logs an
  "insmod failed" message, check `sudo ausearch -m avc -ts boot | grep cs8409`.

After a kernel update (`rpm-ostree upgrade` and a reboot), the speakers are silent until:

```bash
bash imac19-1-bazzite/persist/cs8409-ctl rebuild    # build + install + swap, no reboot needed
```

Other commands: `fix-audio` (re-apply the profile, PCM level and default sink now), `nosleep` / `sleep`
(block or allow suspend, see below), `uninstall [--purge]`.

`rebuild` needs the kernel headers for the running kernel, `gcc`, `make`, `patch` (or `gpatch` from brew) and
internet access, as the manual build does.

### Suspend breaks the speakers

The first working setup went silent after the iMac suspended and woke up, even though PipeWire, the card, the
profile and the hardware pointer all looked normal. The driver's own notes say sleep is untested, and
nothing re-initialises the amplifiers on wake. Until that is handled, block suspend with
`cs8409-ctl nosleep` (it masks the sleep targets; `cs8409-ctl sleep` undoes it).

If it goes silent after a wake, `cs8409-ctl swap` re-runs the amplifier setup and probably restores sound
without a reboot: unbinding only the codec driver should keep the codec's cached subsystem ID. That is
not confirmed yet.

## 3. Set up the speakers

The speakers must use the PipeWire **Pro Audio** profile so you get one 4-channel sink:

```bash
pactl set-card-profile alsa_card.pci-0000_00_1f.3 pro-audio
pactl list short sinks                 # expect alsa_output.pci-0000_00_1f.3.pro-output-0
```

Generate the filter chain, restart audio, and make the new virtual sink the default:

```bash
bash imac19-1-bazzite/make-imac-speakers.sh
systemctl --user restart pipewire pipewire-pulse wireplumber
wpctl status                           # find the id of "iMac Speakers" (imac_speakers)
wpctl set-default <id>
wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.25
```

`wpctl` volume is a cubic scale (0.10 is about -60 dB), so small numbers are already quiet.
0.25 was a sensible starting level here; adjust to taste. Remove the config again with `bash imac19-1-bazzite/make-imac-speakers.sh --remove`.

### What the script does

It creates a virtual stereo sink, `imac_speakers`, which feeds the four hardware channels through
a PipeWire filter chain. Every run writes a **complete** config from its variables; anything you
leave out goes back to its default, so repeat your settings on each run.

Signal path: subsonic high-pass, bass shelf, mid peaking filter, treble shelf, automatic headroom
(the largest boost is subtracted from the overall level so boosts cannot clip), then the crossover
into the four drivers. Filters use explicit biquad coefficients (`bq_raw`) so they behave the same
across PipeWire versions.

| Variable | Default | Meaning |
|---|---|---|
| `LT` | `off` | `on` uses the left tweeter (see below). `off` mutes it |
| `LT_GAIN_DB` | `0` | Left tweeter level trim, only with `LT=on` |
| `HIGHS` | `stereo` | `mono` sends a mono mix of both channels' highs to the right tweeter and keeps both woofers below `XOVER` |
| `XOVER` | `2000` | Hz, tweeter/woofer crossover (4th-order Linkwitz-Riley). Minimum 1000 |
| `LW_LP` | `6000` | Hz, left woofer low-pass in the default layout (ignored by `HIGHS=mono` and `LT=on`) |
| `LW_GAIN_DB` `RW_GAIN_DB` `RT_GAIN_DB` | `0` | per-driver trims |
| `SUB_HP` | `50` | Hz, subsonic high-pass |
| `BASS_DB` `BASS_FREQ` | `0` `150` | low shelf (-12 to +6 dB, 40 to 400 Hz) |
| `MID_DB` `MID_FREQ` `MID_Q` | `0` `800` `0.8` | mid cut or boost |
| `TREBLE_DB` `TREBLE_FREQ` | `0` `5000` | high shelf (-12 to +6 dB, 2 to 12 kHz) |

**Tweeter protection:** `XOVER` below 1000 Hz is refused because it could damage the tweeters.
Do not edit the generated config to lower it.

Starting points (they were chosen by ear on one machine, so treat them as examples):

```bash
# fuller, "smile" shaped balance, left tweeter off
BASS_DB=4 TREBLE_DB=3 MID_DB=-2 LW_LP=9000 bash imac19-1-bazzite/make-imac-speakers.sh

# clearer treble: one tweeter plays the mono sum of the highs, woofers stay below the crossover
HIGHS=mono SUB_HP=70 BASS_DB=3 TREBLE_DB=1 MID_DB=-2 bash imac19-1-bazzite/make-imac-speakers.sh

# use the left tweeter, turned down
LT=on LT_GAIN_DB=-6 SUB_HP=70 BASS_DB=3 TREBLE_DB=1 MID_DB=-2 bash imac19-1-bazzite/make-imac-speakers.sh
```

Each layout's filter responses were checked in a sandbox PipeWire instance against independent
calculations. Whether it sounds good was judged by ear on a single iMac.

### Tuning without equipment

Keep the volume and listening position fixed, use a few familiar tracks, change one variable by
1 to 2 dB at a time, and re-check the next day. Pink noise (`speaker-test -t pink -c 2 -l 1`)
should sound even; a sine sweep shows level dips at the crossover. For a measured result use a
calibration microphone with Room EQ Wizard, as the Asahi Linux project did for Apple's laptops.
Apple's own macOS tuning is not available in a usable form: the Windows Boot Camp driver does not
contain it (Boot Camp audio on these machines is widely reported as muffled), and the macOS
processing (EQ, bass enhancement, dynamic range compression, spatial effects) lives in macOS audio
software that this project does not replicate.

## The left tweeter

On the iMac this was developed on, the left tweeter (or its amplifier channel) produces a loud
record-player-style crackle at all frequencies, scaling with signal level, with no noise when idle.
The other three drivers are clean. Swapping which TDM slot the left and right tweeter amplifiers
use (`experiments/cs8409-swap-tweeter-slots.patch`) moved the crackle with the physical speaker,
not with the data slot, so it is a hardware fault and not something the driver can fix.
By default the script therefore mutes channel 0. If your iMac is healthy, use `LT=on`.

## Open problems

- **Persistence.** The boot hook, per-kernel modules and login service are written and their logic tested with
  stubs, but not yet confirmed on real hardware across a reboot. If the hook does not take effect, `cs8409-ctl swap`
  still works as before. Possible reasons: audio drivers loaded from the initramfs (where `/etc/modprobe.d` is
  not applied), or SELinux refusing to load the module.
- **Kernel updates.** The `.ko` has to be rebuilt for every new kernel (`cs8409-ctl rebuild`). It is not automatic:
  an automatic rebuild at boot would need network and the brew `gpatch` in a system service.
- **Suspend.** Silences the speakers; see above.
- **Microphone.** Input is incomplete upstream (`BAD INPUT MUX MATCH!!` in the log).
- **Hardware volume.** There is none; the PipeWire filter chain provides the level control.

## Credits and licence

The driver is by David Jo and contributors (see the upstream project); the jack-table change is
taken from upstream pull request #250. The licence is the repository's `LICENSE`.
