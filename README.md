# Proxmox LVM & Thin-Pool Configuration Audit

A lightweight, zero-bloat Bash audit tool for **Proxmox VE** that inspects all LVM / LVM-Thin volumes across your Volume Groups and checks VM/LXC disk configurations for performance and thin-provisioning best practices.

## Why this tool?

In Proxmox VE, it is easy to lose track of thin-provisioned storage and disk flags across dozens of VMs and containers:
- **Reclaimable Space (`No TRIM?`):** Detects disks sitting at `100%` allocation because `Discard` or `SSD emulation` is disabled or `fstrim` hasn't been run.
- **Performance Flags:** Checks at a glance if `IO-Thread`, `SSD emulation`, `Discard`, and `Write-back` cache are enabled per disk.
- **Orphaned & Unused Disks:** Identifies `UNUSED` disks still attached to configs, `ORPHAN` volumes missing from configs, or `NO OWNER` LVs without an existing VM/LXC.
- **Real Thin-Pool Capacity:** `vgs` often shows `0.00g` free when a Thin-Pool claims the whole VG. This tool calculates the **real physical free space** and your **overprovisioning ratio**.

---

## Example Output

```text
Proxmox LVM & Thin-Pool Configuration Audit (VGs: pve vg_nvme)
--------------------------------------------------------------------------------------------------------------------------------
Type   VG              LV-Name                        Virt.Sz    RealUsed   IO-Thr   Cache    SSD    Disc.  Ratio    Status
--------------------------------------------------------------------------------------------------------------------------------
VM     pve             vm-104-disk-0                  55.00G     36.87G     ON       WB       ON     ON     11.83%   OK
VM     vg_nvme         vm-100-disk-0                  50.00G     50.00G     ON       WB       OFF    ON     2.68%    No TRIM?
LXC    vg_nvme         vm-101-disk-0                  8.00G      7.86G      ---      ---      ---    ---    0.43%    OK
VM     vg_nvme         vm-104-disk-1                  60.00G     60.00G     OFF      Def      OFF    OFF    3.22%    UNUSED (GUI)
--------------------------------------------------------------------------------------------------------------------------------
VG & Thin-Pool Status (Real Physical Usage):
VG              Pool-Size    Real-Used    Real-Free    Usage      Overprov.
--------------------------------------------------------------------------------
pve             1754.72G     499.74G      1254.98G     28.48%     0.91x
--------------------------------------------------------------------------------------------------------------------------------
```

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

## Example Output
![Proxmox LVM & Thin-Pool Audit Screenshot](docs/pve-lvm-audit.png)

---

## Column & Status Reference

### Columns
- **Type:** `VM` (QEMU), `LXC` (Container), or `EXT` (External/Unassigned LV).
- **Virt.Sz:** Provisioned virtual disk size.
- **RealUsed:** Actual physical space consumed in the Thin-Pool (`Data%`).
- **IO-Thr:** `ON` if `iothread=1` is set (requires *VirtIO SCSI single* controller).
- **Cache:** `WB` (`cache=writeback`) or `Def` (Default / No cache).
- **SSD:** `ON` if `ssd=1` (SSD emulation) is enabled.
- **Disc.:** `ON` if `discard=on` is enabled.
- **Ratio:** Percentage of `Virt.Sz` relative to the total Volume Group capacity.

### Status Badges
- **`OK`**: Volume is properly attached and within normal thin-pool usage.
- **`No TRIM?`**: Volume reports `100%` usage. Enable *Discard* + *SSD emulation* and run `fstrim -av` inside the VM (or `pct fstrim <VMID>` on the host for LXC).
- **`UNUSED (GUI)`**: Disk is detached (`unusedX`) in the VM config and can be removed in the Proxmox Web UI if no longer needed.
- **`ORPHAN`**: Volume has a VMID prefix, and the config exists, but the disk is not referenced in the config file.
- **`NO OWNER`**: No matching VM or LXC config exists for this volume.
- **`SNAPSHOT` / `RAM-STATE` / `TEMPLATE` / `CLOUDINIT` / `EFI/TPM`**: Special Proxmox volumes automatically excluded from false-positive TRIM warnings.

---

## License

This project is licensed under the **MIT License**.
