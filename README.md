# ThinkPad X13 Gen 1 — OEM Dolby speaker tuning on PipeWire

[简体中文](README.zh-CN.md)

Port the **factory Dolby tuning** of the ThinkPad X13 Gen 1 (Intel) built-in
speakers to Linux: extract the tuning parameters from Lenovo's official
Windows driver, convert them with the open-source
[speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects)
converter, and deploy the result as a user-level **PipeWire filter chain**
that only ever touches the built-in speaker sink.

> **What this is / is not**
> - This is a conversion of the OEM per-model speaker tuning data. It is
>   **not** the official Dolby APO, carries **no** Dolby Atmos / Dolby Audio
>   certification, and enables no proprietary Dolby decoder or renderer.
> - The Lenovo driver package and the Dolby tuning data are **not included**
>   in this repository (they remain Lenovo/Dolby property). You download the
>   driver from Lenovo yourself; the installer verifies it by SHA256.

## Verified reference machine

| Item | Value |
|---|---|
| Model | ThinkPad X13 Gen 1, Intel (machine types 20T2 / 20T3) |
| Codec | Realtek ALC257 (0x10ec0257), subsystem Lenovo 17aa:22af |
| Driver | Lenovo DS544157, Realtek Audio 6.0.9045.1 (`n2ya116w.exe`) |
| Tuning | DAX3 XML, tuning_version 10, endpoint `internal_speaker`, 48 kHz stereo |
| Converter | speaker-tuning-to-easyeffects **v2026.11.1** (pinned) |
| Profile | `music` (Balanced voicing) |
| Chain | convolver (per-channel IR) → LSP multiband compressor (8 bands) → LSP limiter (−1 dB) |

The full evidence chain — how the driver, INF bindings and tuning XML were
matched to the measured hardware IDs — is in
[docs/driver-match.md](docs/driver-match.md); measured conversion results
and the acceptance checklist are in
[docs/implementation-report.md](docs/implementation-report.md) (Chinese).

## Requirements

- Arch Linux with PipeWire + WirePlumber (the scripts use `pacman`; adapt
  the package step for other distros)
- Packages: `python-numpy python-scipy lsp-plugins-lv2 lilv-tools`
  (the installer checks and offers to install them — the only step that
  uses sudo)

## Usage

```bash
git clone https://github.com/Sanchenz18/x13-dolby-pipewire.git
cd x13-dolby-pipewire
scripts/install.sh            # interactive, asks at each consequential step
scripts/install.sh --dry-run  # read-only rehearsal, changes nothing
scripts/install.sh --yes      # accept all recommended defaults
```

The installer walks through: preflight → dependencies → driver download &
SHA256 check → unpack & hardware match (Gate B) → pinned upstream converter
→ offline staging conversion & validation → backup of your current audio
config → deploy → audio service restart (brief mute, asks first) →
automated verification → manual test prompts (headphone plug/unplug,
listening A/B, 15-minute stability). It is idempotent: re-running skips
finished steps. UI language follows your system locale (Chinese for `zh*`,
English otherwise).

Rollback at any time:

```bash
scripts/rollback.sh   # manifest-driven: removes/restores exactly what was deployed
```

## Safety properties

- User-level only; never reboots the machine, never touches kernel, BIOS,
  ALSA quirks or firmware.
- The filter applies to the built-in speakers only — headphones use a
  separate profile/sink and stay unfiltered (verified routing; the
  installer still asks you to confirm by plugging/unplugging).
- Every step stops on failure with a reason and a suggested next action;
  nothing is deployed before the offline staging output validates.
- Rollback is precise: added files are removed only if their hash still
  matches the deploy manifest; overwritten files are restored from backup;
  conflicts are reported, never overwritten.

## Adapting to another machine

All machine-specific values (driver URL/SHA256, tuning XML name/SHA256,
pinned upstream commit, profile, sink) live in the `CONFIG` section at the
top of `scripts/install.sh`. For a different model you must redo the
matching work (Gate B): find the driver for your exact machine type, and
verify codec ID + subsystem ID → INF binding → tuning XML before converting.
Do not reuse another model's tuning file.

## Credits & license

- Converter: [speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects)
  by Antoine Cellerier — this project pins and drives it, all conversion
  credit is his.
- The scripts and documentation in this repository are released under the
  [MIT License](LICENSE). The MIT license does **not** cover Lenovo's
  driver package or Dolby's tuning data, which are not distributed here.
