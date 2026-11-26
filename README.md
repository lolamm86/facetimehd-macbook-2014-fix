# facetimehd-linux-installer

An idempotent Bash script to automate the installation of the Broadcom/iSight FaceTime HD webcam (`facetimehd` / `bcwc_pcie`) firmware, sensor calibration data, and DKMS kernel driver on older MacBook Pro/Air laptops running Debian (or Debian-based distributions).

Linux distributions do not ship the proprietary firmware or sensor calibration tables required by this webcam out of the box. This script installs the necessary build tools, extracts the firmware and calibration files from Apple's Boot Camp package, and registers the driver with **DKMS** so it automatically rebuilds whenever your kernel is updated.

## What it does

- **Preflight checks:** Verifies Debian environment, `sudo` access, `non-free` repository availability (for `unrar`), Broadcom PCI device (`14e4:1570`), and Secure Boot status.
- **Installs dependencies:** Pulls build tools, `dkms`, `unrar`, and both `linux-headers-$(uname -r)` and the architecture headers metapackage (`linux-headers-<arch>`).
- **Builds & installs firmware:** Clones `patjak/facetimehd-firmware` and installs `firmware.bin` into `/usr/lib/firmware/facetimehd` (skips if already present).
- **Extracts sensor calibration:** Downloads Apple's Boot Camp package (`bootcamp5.1.5769.zip`), extracts only `AppleCamera64.exe`, carves out the four `.dat` calibration files using byte-accurate `dd` offsets, and verifies their exact file sizes.
- **Installs driver via DKMS:** Clones `patjak/bcwc_pcie`, cleans up any older `facetimehd` DKMS entries, registers the module under `/usr/src/facetimehd-git.<commit>`, and builds it for the running kernel.
- **Configures boot persistence:** Blacklists the conflicting `bdc_pci` module in `/etc/modprobe.d/facetimehd.conf` and enables automatic loading via `/etc/modules-load.d/facetimehd.conf`.
- **Verifies video device:** Detects the exact `/dev/video*` node bound to `facetimehd` and offers an optional live preview with `mpv`.

## Prerequisites

The `unrar` package is required to unpack `AppleCamera64.exe`. On Debian, `unrar` resides in the **`non-free`** component. Make sure `non-free` is enabled in `/etc/apt/sources.list` (or `/etc/apt/sources.list.d/debian.sources`) before running the script.

> **Note on Secure Boot:** If Secure Boot is enabled on your machine, the unsigned DKMS kernel module will not load unless you sign it with a Machine Owner Key (MOK).

## How to use

Run the script as a regular user (it invokes `sudo` internally when needed):

```bash
chmod +x camara_web_debian.sh
./camara_web_debian.sh
```

### Optional environment variables

- **`FORCE=1`**: Re-downloads and reinstalls `firmware.bin` and the `.dat` calibration files even if they already exist on disk.
- **`BOOTCAMP_SHA256=<hash>`**: Aborts the installation if the downloaded Boot Camp ZIP file does not match the expected SHA-256 checksum.

Example:

```bash
FORCE=1 BOOTCAMP_SHA256=<expected_sha256> ./camara_web_debian.sh
```

## Kernel updates & maintenance

Because the driver is registered with **DKMS** and the `linux-headers-<arch>` metapackage is installed, **you do not need to re-run this script after kernel updates**. Debian will automatically recompile the `facetimehd` module whenever a new kernel image is installed.

If you ever want to pull upstream changes from `patjak/bcwc_pcie`, simply run `./camara_web_debian.sh` again—it will reuse the existing firmware/calibration files and replace the DKMS module with the latest commit.

## Credits

This script is an automation wrapper around the reverse-engineering and driver work by **patjak** and the Linux community:

- [patjak/facetimehd-firmware](https://github.com/patjak/facetimehd-firmware)
- [patjak/bcwc_pcie](https://github.com/patjak/bcwc_pcie)
