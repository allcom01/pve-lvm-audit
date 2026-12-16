#!/bin/bash
export LC_ALL=C

# Colors
RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
GRAY='\033[0;90m'
NC='\033[0m'

# Default flags
NVME_ONLY=false
ALWAYS_SUM=false
FILTER_IDS_RAW=""

show_help() {
    echo -e "${BLUE}Proxmox LVM & Thin-Pool Configuration Audit${NC}"
    echo "Audits VM/LXC virtual disks on LVM/LVM-Thin for TRIM/Discard, SSD emulation, IO-Threads, and real space usage."
    echo ""
    echo "Usage: $0 [OPTIONS] [VMID1,VMID2,...]"
    echo ""
    echo "Options:"
    echo "  -n, --nvme      Only scan Volume Groups backed by NVMe devices"
    echo "  -s, --sum       Always show the total summary row (even without ID filter)"
    echo "  -h, --help      Show this help message and exit"
    echo ""
    echo "Examples:"
    echo "  $0                    # Audit all VGs and VMs/LXCs"
    echo "  $0 100,112,124        # Audit only specific VM/LXC IDs (includes summary)"
    echo "  $0 --nvme --sum       # Audit only NVMe VGs and show total summary"
}

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        -n|--nvme)
            NVME_ONLY=true
            shift
            ;;
        -s|--sum)
            ALWAYS_SUM=true
            shift
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        -*)
            echo -e "${RED}Unknown option: $1${NC}"
            show_help
            exit 1
            ;;
        *)
            FILTER_IDS_RAW=$(echo "$1" | tr -d ' ')
            shift
            ;;
    esac
done

# Check root privileges
if [[ $EUID -ne 0 ]]; then
    echo -e "${RED}Error: This script must be run as root on a Proxmox VE host.${NC}"
    exit 1
fi

# Check required tools
for cmd in lvs vgs pvs bc; do
    if ! command -v "$cmd" &> /dev/null; then
        echo -e "${RED}Error: Required command '$cmd' is not installed.${NC}"
        [[ "$cmd" == "bc" ]] && echo "Install it via: apt update && apt install -y bc"
        exit 1
    fi
done

# Setup ID filter array
FILTER_IDS=()
if [ -n "$FILTER_IDS_RAW" ]; then
    IFS=',' read -r -a FILTER_IDS <<< "$FILTER_IDS_RAW"
    ALWAYS_SUM=true
fi

is_id_allowed() {
    local check_id="$1"
    if [ ${#FILTER_IDS[@]} -eq 0 ]; then
        return 0
    fi
    if [ -z "$check_id" ]; then
        return 1
    fi
    for id in "${FILTER_IDS[@]}"; do
        if [[ "$id" == "$check_id" ]]; then
            return 0
        fi
    done
    return 1
}

# Helper function to align columns cleanly despite ANSI color codes
col_pad() {
    local text="$1"
    local color="$2"
    local width="$3"
    printf "${color}%-${width}s${NC}" "$text"
}

VG_COLORS=("$BLUE" "$PURPLE" "$CYAN" "$WHITE")
COLOR_IDX=0

# Detect target Volume Groups
if [ "$NVME_ONLY" = true ]; then
    TARGET_VGS=$(pvs --noheadings -o pv_name,vg_name | awk '$1 ~ /nvme/ && $2 != "" && $2 != "boot" {print $2}' | sort -u | paste -sd " " - | tr -d '\r\n')
else
    TARGET_VGS=$(vgs --noheadings -o vg_name | awk '$1 != "" && $1 != "boot" {print $1}' | sort -u | paste -sd " " - | tr -d '\r\n')
fi

if [ -z "$TARGET_VGS" ]; then
    echo -e "${RED}No matching Volume Groups found!${NC}"
    exit 1
fi

HEADER_EXTRA=""
if [ ${#FILTER_IDS[@]} -gt 0 ]; then
    HEADER_EXTRA=" | Filter IDs: ${YELLOW}${FILTER_IDS_RAW}${BLUE}"
fi

echo -e "${BLUE}Proxmox LVM & Thin-Pool Configuration Audit (VGs: $TARGET_VGS${HEADER_EXTRA})${NC}"
LINE="--------------------------------------------------------------------------------------------------------------------------------"
echo "$LINE"
printf "%-6s %-15s %-30s %-10s %-10s %-8s %-8s %-6s %-6s %-8s %-15s\n" \
    "Type" "VG" "LV-Name" "Virt.Sz" "RealUsed" "IO-Thr" "Cache" "SSD" "Disc." "Ratio" "Status"
echo "$LINE"

SUM_VIRT=0
SUM_REAL=0
SUM_RATIO=0
MATCH_COUNT=0

for VG in $TARGET_VGS; do
    CURRENT_VG_COLOR=${VG_COLORS[$COLOR_IDX]}
    COLOR_IDX=$(( (COLOR_IDX + 1) % ${#VG_COLORS[@]} ))

    VG_SIZE=$(vgs "$VG" --units g --noheadings -o vg_size | tr -d 'g' | tr ',' '.' | xargs)

    # Exclude internal LVM metadata, thin-pools, and PVE host system LVs (root, swap, data)
    mapfile -t LVS_DATA < <(lvs "$VG" --units g --noheadings -o lv_name,vg_name,lv_size,data_percent --nolocking | grep -vE "\[|tp_|^\s*(root|swap|data)\b" | sort -V -k 1)

    for line in "${LVS_DATA[@]}"; do
        read -r lv vg_curr size data_pct <<< "$line"
        [[ -z "$data_pct" || "$data_pct" == "-" ]] && data_pct="100.00"

        vmid=$(echo "$lv" | grep -oE '(vm|base|subvol)-[0-9]+-' | grep -oE '[0-9]+')

        if ! is_id_allowed "$vmid"; then
            continue
        fi

        size_gb=$(printf "%.2f" "$(echo "$size" | tr -d 'g' | tr ',' '.')")
        real_gb=$(printf "%.2f" "$(echo "scale=4; $size_gb * $data_pct / 100" | bc)")
        ratio_vg=$(printf "%.2f" "$(echo "scale=4; ($size_gb * 100) / $VG_SIZE" | bc)")

        SUM_VIRT=$(printf "%.2f" "$(echo "scale=4; $SUM_VIRT + $size_gb" | bc)")
        SUM_REAL=$(printf "%.2f" "$(echo "scale=4; $SUM_REAL + $real_gb" | bc)")
        SUM_RATIO=$(printf "%.2f" "$(echo "scale=4; $SUM_RATIO + $ratio_vg" | bc)")
        MATCH_COUNT=$((MATCH_COUNT + 1))

        t_io="OFF";    c_io="$RED"
        t_cache="Def"; c_cache="$YELLOW"
        t_ssd="OFF";   c_ssd="$RED"
        t_disc="OFF";  c_disc="$RED"
        t_type="EXT";  c_type="$GRAY"
        t_stat="OK";   c_stat="$GREEN"
        conf=""

        if [ -f "/etc/pve/qemu-server/${vmid}.conf" ]; then
            t_type="VM"; c_type="$NC"
            conf="/etc/pve/qemu-server/${vmid}.conf"
        elif [ -f "/etc/pve/lxc/${vmid}.conf" ]; then
            t_type="LXC"; c_type="$NC"
            conf="/etc/pve/lxc/${vmid}.conf"
        fi

        if [ -n "$conf" ]; then
            base_lv=$(echo "$lv" | sed -E 's/^snap_(vm-[0-9]+-disk-[0-9]+)_.*/\1/')
            line_match=$(grep -E "(^|:|/)${base_lv}(,|$)" "$conf" | head -n1)

            if [[ "$lv" == snap_* ]]; then
                t_stat="SNAPSHOT"; c_stat="$CYAN"
                t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
            elif [[ "$lv" == *-state-* ]]; then
                t_stat="RAM-STATE"; c_stat="$CYAN"
                t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
            elif [[ "$lv" == *-cloudinit ]]; then
                t_stat="CLOUDINIT"; c_stat="$GRAY"
                t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
            elif [ -z "$line_match" ]; then
                t_stat="ORPHAN"; c_stat="$PURPLE"
            elif [[ "$line_match" == "unused"* ]]; then
                t_stat="UNUSED (GUI)"; c_stat="$PURPLE"
            else
                if [ "$t_type" == "LXC" ]; then
                    t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
                else
                    [[ "$line_match" == *"iothread=1"* ]]      && { t_io="ON";    c_io="$GREEN"; }
                    [[ "$line_match" == *"cache=writeback"* ]] && { t_cache="WB"; c_cache="$GREEN"; }
                    [[ "$line_match" == *"ssd=1"* ]]           && { t_ssd="ON";   c_ssd="$GREEN"; }
                    [[ "$line_match" == *"discard=on"* ]]      && { t_disc="ON";  c_disc="$GREEN"; }
                fi

                if [[ "$lv" == base-* ]]; then
                    t_stat="TEMPLATE"; c_stat="$CYAN"
                elif (( $(echo "$size_gb < 0.05" | bc -l) )); then
                    t_stat="EFI/TPM"; c_stat="$GRAY"
                    t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
                elif [[ "$data_pct" == "100.00" ]]; then
                    if [[ "$t_type" == "VM" && "$t_disc" == "ON" && "$t_ssd" == "ON" ]]; then
                        t_stat="100% Full"; c_stat="$CYAN"
                    else
                        t_stat="No TRIM?"; c_stat="$YELLOW"
                    fi
                fi
            fi
        else
            t_stat="NO OWNER"; c_stat="$PURPLE"
            t_io="---"; c_io="$GRAY"; t_cache="---"; c_cache="$GRAY"; t_ssd="---"; c_ssd="$GRAY"; t_disc="---"; c_disc="$GRAY"
        fi

        printf "%b %b %-30s %-10s %-10s %b %b %b %b %-8s %b\n" \
            "$(col_pad "$t_type" "$c_type" 6)" \
            "$(col_pad "$vg_curr" "$CURRENT_VG_COLOR" 15)" \
            "$lv" \
            "${size_gb}G" \
            "${real_gb}G" \
            "$(col_pad "$t_io" "$c_io" 8)" \
            "$(col_pad "$t_cache" "$c_cache" 8)" \
            "$(col_pad "$t_ssd" "$c_ssd" 6)" \
            "$(col_pad "$t_disc" "$c_disc" 6)" \
            "${ratio_vg}%" \
            "$(col_pad "$t_stat" "$c_stat" 15)"
    done
done

if [ "$ALWAYS_SUM" = true ]; then
    echo "$LINE"
    SUM_LABEL="Total (${MATCH_COUNT} Volumes)"
    printf "%b %-15s %-30s %-10s %-10s %-8s %-8s %-6s %-6s %-8s %-15s\n" \
        "$(col_pad "SUM" "$CYAN" 6)" \
        "" \
        "$SUM_LABEL" \
        "${SUM_VIRT}G" \
        "${SUM_REAL}G" \
        "" "" "" "" \
        "${SUM_RATIO}%" \
        ""
fi

echo "$LINE"
echo -e "${BLUE}VG & Thin-Pool Status (Real Physical Usage):${NC}"
printf "%-15s %-12s %-12s %-12s %-10s %-10s %-10s\n" "VG" "Pool-Size" "Real-Used" "Real-Free" "Usage" "Meta" "Overprov."
echo "------------------------------------------------------------------------------------------"

for VG in $TARGET_VGS; do
    TP_INFO=$(lvs "$VG" --units g --noheadings -o lv_size,data_percent,metadata_percent,lv_attr --nolocking | awk '$4 ~ /^t/ {print $1, $2, $3; exit}')
    VIRT_SUM=$(lvs "$VG" --units g --noheadings -o lv_size,lv_attr --nolocking | grep -vE "^\[|tp_|^\s*(root|swap|data)\b" | awk '$2 !~ /^t/ {gsub("g","",$1); gsub(",",".",$1); sum+=$1} END {printf "%.2f", sum}')
    [[ -z "$VIRT_SUM" ]] && VIRT_SUM="0.00"

    if [ -n "$TP_INFO" ]; then
        read -r tp_size tp_pct tp_meta <<< "$TP_INFO"
        tp_size_gb=$(echo "$tp_size" | tr -d 'g' | tr ',' '.')
        tp_pct=$(echo "$tp_pct" | tr ',' '.')
        tp_meta=$(echo "$tp_meta" | tr ',' '.')

        tp_used_gb=$(printf "%.2f" "$(echo "scale=4; $tp_size_gb * $tp_pct / 100" | bc)")
        tp_free_gb=$(printf "%.2f" "$(echo "scale=4; $tp_size_gb - $tp_used_gb" | bc)")
        over_prov=$(printf "%.2f" "$(echo "scale=4; $VIRT_SUM / $tp_size_gb" | bc)")

        c_pct="$GREEN"
        (( $(echo "$tp_pct > 75.0" | bc -l) )) && c_pct="$YELLOW"
        (( $(echo "$tp_pct > 85.0" | bc -l) )) && c_pct="$RED"

        c_meta="$GREEN"
        (( $(echo "$tp_meta > 75.0" | bc -l) )) && c_meta="$YELLOW"
        (( $(echo "$tp_meta > 85.0" | bc -l) )) && c_meta="$RED"

        c_over="$GREEN"
        (( $(echo "$over_prov > 1.0" | bc -l) )) && c_over="$YELLOW"
        (( $(echo "$over_prov > 1.5" | bc -l) )) && c_over="$RED"

        printf "%-15s %-12s %-12s %-12s %b %b %b\n" \
            "$VG" \
            "${tp_size_gb}G" \
            "${tp_used_gb}G" \
            "${tp_free_gb}G" \
            "$(col_pad "${tp_pct}%" "$c_pct" 10)" \
            "$(col_pad "${tp_meta}%" "$c_meta" 10)" \
            "$(col_pad "${over_prov}x" "$c_over" 10)"
    else
        vg_s=$(vgs "$VG" --units g --noheadings -o vg_size | tr -d 'g' | tr ',' '.' | xargs)
        vg_f=$(vgs "$VG" --units g --noheadings -o vg_free | tr -d 'g' | tr ',' '.' | xargs)
        vg_u=$(printf "%.2f" "$(echo "scale=4; $vg_s - $vg_f" | bc)")
        printf "%-15s %-12s %-12s %-12s %-10s %-10s %-10s\n" "$VG" "${vg_s}G" "${vg_u}G" "${vg_f}G" "Thick" "---" "---"
    fi
done

echo "$LINE"
echo ""
echo -e "${BLUE}HELP & LEGEND:${NC}"
echo -e "Filter : Pass comma-separated VMIDs, e.g. '$0 100,112,124'"
echo -e "Ratio  : Percentage of virtual disk size (Virt.Sz) relative to the total VG capacity."
echo -e "IO-Thr : Performance boost for VMs. Requires 'VirtIO SCSI single' controller."
echo -e "Cache  : ${GREEN}WB${NC} = Write-back (Fast, safe with UPS). ${YELLOW}Def${NC} = No Cache (Safer, slower)."
echo -e "SSD    : Emulates SSD hardware so guest OS knows TRIM is supported."
echo -e "Disc.  : 'Discard' passes deleted guest blocks back to the Thin-Pool."
echo -e "Meta   : Thin-Pool metadata usage. High usage (>85%) risks locking the pool read-only."
echo -e "Status : ${YELLOW}No TRIM?${NC} -> Run 'fstrim -av' inside the VM (or 'pct fstrim <ID>' on host) to reclaim space."
echo -e "         ${CYAN}100% Full${NC} -> Discard & SSD are ON, disk is physically full (e.g. Swap or full FS)."
