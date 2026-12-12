# Proxmox LVM & Thin-Pool Configuration Audit

A lightweight, zero-bloat Bash audit tool for **Proxmox VE** that inspects all LVM / LVM-Thin volumes across your Volume Groups and checks VM/LXC disk configurations for performance and thin-provisioning best practices.

## Why this tool?

In Proxmox VE, it is easy to lose track of thin-provisioned storage and disk flags across dozens of VMs and containers:
- **Reclaimable Space (`No TRIM?` vs. `100% Full`):** Detects disks sitting at `100%` allocation because `Discard` or `SSD emulation` is disabled or `fstrim` hasn't been run, while cleanly distinguishing volumes that are genuinely full despite active TRIM flags.
- **Performance Flags:** Checks at a glance if `IO-Thread`, `SSD emulation`, `Discard`, and `Write-back` cache are enabled per disk.
- **Orphaned & Unused Disks:** Identifies `UNUSED` disks still attached to configs, `ORPHAN` volumes missing from configs, or `NO OWNER` LVs without an existing VM/LXC.
- **Real Thin-Pool Capacity:** `vgs` often shows `0.00g` free when a Thin-Pool claims the whole VG. This tool calculates the **real physical free space** and your **overprovisioning ratio**.

---
## Example Output
![Proxmox LVM & Thin-Pool Audit Screenshot](docs/pve-lvm-audit.png)
---

## Prerequisites

- Proxmox VE host (`root` access required to read `/etc/pve/` and LVM metadata)
- `bc` (Basic Calculator)

If `bc` is not installed on your Proxmox host:
```bash
apt update && apt install -y bc
```

---

## Installation & Quick Start

Download the script directly onto your Proxmox node and make it executable:

```bash
wget -O /usr/local/bin/pve-lvm-audit.sh https://raw.githubusercontent.com/allcom01/pve-lvm-audit/main/pve-lvm-audit.sh
chmod +x /usr/local/bin/pve-lvm-audit.sh
```

Run it from anywhere:
```bash
pve-lvm-audit.sh
```

---

## Usage & Options

```bash
pve-lvm-audit.sh [OPTIONS] [VMID1,VMID2,...]
```

| Option / Argument | Description |
| :--- | :--- |
| *(no arguments)* | Audits all Volume Groups and all VMs/LXCs. |
| `100,112,124` | Filters output to specific comma-separated VM/LXC IDs and displays a `SUM` row. |
| `-n`, `--nvme` | Only scans Volume Groups backed by NVMe devices (`/dev/nvme*`). |
| `-s`, `--sum` | Always displays the total `SUM` row, even when no ID filter is set. |
| `-h`, `--help` | Displays the CLI help message. |

### Examples

```bash
# Audit all VGs and containers/VMs
pve-lvm-audit.sh

# Check only specific VMs (e.g., before migration or cleanup)
pve-lvm-audit.sh 104,112,120

# Audit only NVMe pools and show total provisioned vs. real used space
pve-lvm-audit.sh --nvme --sum
```

---

## Column & Status Reference


### Volume Columns
- **Type:** `VM` (QEMU), `LXC` (Container), or `EXT` (External/Unassigned LV).
- **Virt.Sz:** Provisioned virtual disk size.
- **RealUsed:** Actual physical space consumed in the Thin-Pool (`Data%`).
- **IO-Thr:** `ON` if `iothread=1` is set (requires *VirtIO SCSI single* controller).
- **Cache:** `WB` (`cache=writeback`) or `Def` (Default / No cache).
- **SSD:** `ON` if `ssd=1` (SSD emulation) is enabled.
- **Disc.:** `ON` if `discard=on` is enabled.
- **Ratio:** Percentage of `Virt.Sz` relative to the total Volume Group capacity.

### Thin-Pool Summary Columns
- **Pool-Size / Real-Used / Real-Free:** Total thin-pool capacity and actual physical space used vs. available.
- **Usage:** Thin-pool data allocation percentage (`>75%` yellow, `>85%` red).
- **Meta:** Thin-pool metadata usage (`metadata_percent`, `>75%` yellow, `>85%` red). High metadata usage (`>85%`) risks locking the thin-pool into read-only mode.
- **Overprov.:** Ratio of total provisioned virtual disk sizes to physical thin-pool capacity (`>1.0x` yellow, `>1.5x` red).

### Status Badges
- **`OK`**: Volume is properly attached and within normal thin-pool usage.
- **`No TRIM?`**: Volume reports `100%` usage without active *Discard* + *SSD emulation* flags (or pending `fstrim`). Enable both flags and run `fstrim -av` inside the VM (or `pct fstrim <VMID>` on the host for LXC).
- **`100% Full`**: Volume reports `100%` usage even though both *Discard* and *SSD emulation* are enabled (e.g., swap disks or genuinely full filesystems).
- **`UNUSED (GUI)`**: Disk is detached (`unusedX`) in the VM config and can be removed in the Proxmox Web UI if no longer needed.
- **`ORPHAN`**: Volume has a VMID prefix, and the config exists, but the disk is not referenced in the config file.
- **`NO OWNER`**: No matching VM or LXC config exists for this volume.
- **`SNAPSHOT` / `RAM-STATE` / `TEMPLATE` / `CLOUDINIT` / `EFI/TPM`**: Special Proxmox volumes automatically excluded from false-positive TRIM warnings.

---
## License

This project is licensed under the **MIT License**.
