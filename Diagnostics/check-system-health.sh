#!/usr/bin/env bash
# check-system-health.sh — Linux crash diagnostics script
# Run with: sudo ./check-system-health.sh

RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

RECOMMENDATIONS=()

header() {
    echo
    echo -e "${CYAN}${BOLD}════════════════════════════════════════════${RESET}"
    echo -e "${CYAN}${BOLD}  $1${RESET}"
    echo -e "${CYAN}${BOLD}════════════════════════════════════════════${RESET}"
}

ok()   { echo -e "  ${GREEN}[OK]${RESET}    $1"; }
warn() { echo -e "  ${YELLOW}[WARN]${RESET}  $1"; }
crit() { echo -e "  ${RED}[CRIT]${RESET}  $1"; }
info() { echo -e "  ${BOLD}[INFO]${RESET}  $1"; }

check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${YELLOW}Note: Some checks (smartctl, full journal) require sudo.${RESET}"
        echo -e "${YELLOW}Re-run with: sudo $0${RESET}"
        echo
    fi
}

# ── 1. System Overview ────────────────────────────────────────────────────────
section_overview() {
    header "SYSTEM OVERVIEW"
    info "Kernel:   $(uname -r)"
    info "Hostname: $(hostname)"
    info "Date:     $(date)"
    info "Uptime:   $(uptime -p 2>/dev/null || uptime)"

    local load
    load=$(cat /proc/loadavg | awk '{print $1, $2, $3}')
    info "Load avg: $load (1m 5m 15m)"

    local cpus
    cpus=$(nproc)
    local load1
    load1=$(cat /proc/loadavg | awk '{print $1}')
    if awk "BEGIN{exit !($load1 > $cpus * 2)}"; then
        warn "Load average is very high ($load1 vs $cpus CPUs)"
        RECOMMENDATIONS+=("High load detected — check for runaway processes with: top or htop")
    else
        ok "Load average looks normal"
    fi
}

# ── 2. Boot History ───────────────────────────────────────────────────────────
section_boot_history() {
    header "BOOT HISTORY (Crash Detection)"

    if ! command -v journalctl &>/dev/null; then
        warn "journalctl not available — cannot check boot history"
        return
    fi

    echo
    journalctl --list-boots 2>/dev/null | tail -20
    echo

    local boot_count
    boot_count=$(journalctl --list-boots 2>/dev/null | wc -l)
    if [[ $boot_count -gt 3 ]]; then
        warn "Found $boot_count recent boots. Check above for unexpected reboots."
        RECOMMENDATIONS+=("Review boot history above — unexpected reboots suggest kernel panics or power loss")
    fi

    echo -e "${BOLD}Critical events from previous boot (-b -1):${RESET}"
    local prev_crit
    prev_crit=$(journalctl -b -1 -p crit..emerg --no-pager 2>/dev/null)
    if [[ -z "$prev_crit" || "$prev_crit" == *"No entries"* ]]; then
        ok "No critical events in previous boot"
    else
        echo "$prev_crit" | tail -30
        crit "Critical events found in previous boot (see above)"
        RECOMMENDATIONS+=("Investigate critical journal events from previous boot: journalctl -b -1 -p crit..emerg")
    fi
}

# ── 3. OOM Killer ─────────────────────────────────────────────────────────────
section_oom() {
    header "OUT OF MEMORY (OOM) EVENTS"

    local oom_events=""
    if command -v journalctl &>/dev/null; then
        oom_events=$(journalctl --no-pager -b -0 2>/dev/null | grep -iE "out of memory|oom.kill|oom_kill" | tail -20)
        if [[ -z "$oom_events" ]]; then
            oom_events=$(journalctl --no-pager 2>/dev/null | grep -iE "out of memory|oom.kill|oom_kill" | tail -20)
        fi
    fi
    if [[ -z "$oom_events" ]]; then
        oom_events=$(dmesg 2>/dev/null | grep -iE "out of memory|oom.kill|killed process")
    fi

    if [[ -n "$oom_events" ]]; then
        crit "OOM killer events detected:"
        echo "$oom_events"
        RECOMMENDATIONS+=("OOM killer fired — consider adding swap space or increasing RAM")
    else
        ok "No OOM killer events found"
    fi

    echo
    echo -e "${BOLD}Current memory usage:${RESET}"
    free -h

    local mem_avail
    mem_avail=$(awk '/MemAvailable/ {print $2}' /proc/meminfo)
    local mem_total
    mem_total=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
    local pct=$(( (mem_total - mem_avail) * 100 / mem_total ))
    if [[ $pct -gt 90 ]]; then
        crit "Memory usage is at ${pct}% — critically low free memory"
        RECOMMENDATIONS+=("Memory critically low (${pct}% used) — close applications or add swap")
    elif [[ $pct -gt 75 ]]; then
        warn "Memory usage is at ${pct}%"
    else
        ok "Memory usage at ${pct}%"
    fi

    # Check swap
    local swap_total
    swap_total=$(awk '/SwapTotal/ {print $2}' /proc/meminfo)
    if [[ "$swap_total" -eq 0 ]]; then
        warn "No swap configured — OOM kills more likely under memory pressure"
        RECOMMENDATIONS+=("No swap space found — create a swapfile to reduce crash risk: sudo fallocate -l 4G /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile")
    else
        ok "Swap is configured"
    fi
}

# ── 4. Kernel Panics & Hardware Errors ───────────────────────────────────────
section_kernel_errors() {
    header "KERNEL ERRORS & PANICS"

    local mce_events
    mce_events=$(dmesg 2>/dev/null | grep -iE "machine check|mce|hardware error|corrected|uncorrected" | tail -20)
    if [[ -n "$mce_events" ]]; then
        crit "Machine Check Events (hardware errors) detected:"
        echo "$mce_events"
        RECOMMENDATIONS+=("MCE hardware errors found — could indicate failing RAM, CPU, or motherboard. Run: sudo mcelog --client or check rasdaemon")
    else
        ok "No Machine Check Events found"
    fi

    local lockup_events
    lockup_events=$(dmesg 2>/dev/null | grep -iE "soft lockup|hard lockup|hung_task|rcu_sched|rcu_bh|watchdog" | tail -20)
    if [[ -n "$lockup_events" ]]; then
        crit "Kernel lockup events detected:"
        echo "$lockup_events"
        RECOMMENDATIONS+=("Kernel lockups found — check for CPU overheating, driver bugs, or overclocking issues")
    else
        ok "No kernel lockup events found"
    fi

    local oops_events
    oops_events=$(dmesg 2>/dev/null | grep -iE "kernel bug|oops|general protection fault|double fault|stack overflow" | tail -20)
    if [[ -n "$oops_events" ]]; then
        crit "Kernel oops/bugs detected:"
        echo "$oops_events"
        RECOMMENDATIONS+=("Kernel oops detected — search for your kernel version + error message online, consider updating kernel")
    else
        ok "No kernel oops/bugs found"
    fi

    if command -v journalctl &>/dev/null; then
        local panic_events
        panic_events=$(journalctl --no-pager 2>/dev/null | grep -i "kernel panic" | tail -10)
        if [[ -n "$panic_events" ]]; then
            crit "Kernel panics found in journal:"
            echo "$panic_events"
            RECOMMENDATIONS+=("Kernel panics detected — check for driver issues or bad hardware. Run: journalctl | grep -i 'kernel panic'")
        else
            ok "No kernel panics in journal"
        fi
    fi
}

# ── 5. GPU / Driver Errors ────────────────────────────────────────────────────
section_gpu() {
    header "GPU & DRIVER ERRORS"

    local gpu_errors
    gpu_errors=$(dmesg 2>/dev/null | grep -iE "gpu|drm.*error|drm.*reset|amdgpu|nouveau|nvidia|i915|radeon" | grep -iE "error|reset|fail|hang|fault|crash|timeout" | tail -20)
    if [[ -n "$gpu_errors" ]]; then
        crit "GPU/driver errors detected:"
        echo "$gpu_errors"
        RECOMMENDATIONS+=("GPU errors found — update GPU drivers or check GPU temperature. For NVIDIA: nvidia-smi; for AMD: radeontop")
    else
        ok "No GPU errors found in dmesg"
    fi

    if command -v journalctl &>/dev/null; then
        local drm_resets
        drm_resets=$(journalctl --no-pager -b 2>/dev/null | grep -iE "gpu reset|amdgpu.*reset|i915.*reset|drm.*hang" | tail -10)
        if [[ -n "$drm_resets" ]]; then
            crit "GPU resets in current boot:"
            echo "$drm_resets"
            RECOMMENDATIONS+=("GPU resets detected — GPU may be overheating or driver is unstable")
        fi
    fi

    # Detect GPU
    if command -v lspci &>/dev/null; then
        echo
        echo -e "${BOLD}Detected GPU(s):${RESET}"
        lspci | grep -iE "vga|3d|display|nvidia|amd|intel.*graphics" 2>/dev/null || info "Could not detect GPU via lspci"
    fi
}

# ── 6. Disk Health ────────────────────────────────────────────────────────────
section_disk() {
    header "DISK HEALTH"

    echo -e "${BOLD}Disk usage:${RESET}"
    df -h | grep -v "tmpfs\|udev\|loop"
    echo

    # Check for near-full disks
    while read -r line; do
        local pct
        pct=$(echo "$line" | awk '{print $5}' | tr -d '%')
        local mount
        mount=$(echo "$line" | awk '{print $6}')
        if [[ "$pct" -ge 95 ]]; then
            crit "Disk $mount is ${pct}% full — critical!"
            RECOMMENDATIONS+=("Disk $mount is ${pct}% full — free up space immediately to prevent crashes")
        elif [[ "$pct" -ge 85 ]]; then
            warn "Disk $mount is ${pct}% full"
        fi
    done < <(df -h | grep -v "tmpfs\|udev\|loop\|Filesystem")

    # Disk I/O errors
    local io_errors
    io_errors=$(dmesg 2>/dev/null | grep -iE "i/o error|ata.*error|nvme.*error|scsi.*error|blk_update_request|failed command|medium error" | tail -20)
    if [[ -n "$io_errors" ]]; then
        crit "Disk I/O errors detected:"
        echo "$io_errors"
        RECOMMENDATIONS+=("Disk I/O errors found — backup your data NOW and run: sudo smartctl -a /dev/sda (or nvme0)")
    else
        ok "No disk I/O errors in dmesg"
    fi

    # Filesystem errors
    local fs_errors
    fs_errors=$(dmesg 2>/dev/null | grep -iE "ext4.*error|btrfs.*error|xfs.*error|filesystem.*error|journal.*abort|checksum error" | tail -10)
    if [[ -n "$fs_errors" ]]; then
        crit "Filesystem errors detected:"
        echo "$fs_errors"
        RECOMMENDATIONS+=("Filesystem errors found — run fsck on next boot or check disk with: sudo fsck /dev/sda1")
    else
        ok "No filesystem errors in dmesg"
    fi

    # SMART check
    if command -v smartctl &>/dev/null; then
        echo
        echo -e "${BOLD}SMART disk health:${RESET}"
        for dev in /dev/sda /dev/sdb /dev/sdc /dev/nvme0 /dev/nvme1; do
            if [[ -b "$dev" ]]; then
                local smart_result
                smart_result=$(smartctl -H "$dev" 2>/dev/null | grep -E "SMART overall|result")
                if echo "$smart_result" | grep -qi "PASSED\|OK"; then
                    ok "$dev: $smart_result"
                elif echo "$smart_result" | grep -qi "FAILED"; then
                    crit "$dev: $smart_result"
                    RECOMMENDATIONS+=("SMART reports $dev is FAILING — replace disk immediately and backup data")
                else
                    info "$dev: $smart_result (run: sudo smartctl -a $dev for full report)"
                fi
            fi
        done
    else
        warn "smartctl not installed — cannot check SMART data"
        RECOMMENDATIONS+=("Install smartmontools for disk health checks: sudo apt install smartmontools")
    fi
}

# ── 7. CPU & Thermal ──────────────────────────────────────────────────────────
section_thermal() {
    header "CPU & THERMAL"

    echo -e "${BOLD}CPU info:${RESET}"
    lscpu 2>/dev/null | grep -E "Model name|Socket|Core|Thread|CPU MHz|CPU max" | head -10
    echo

    if command -v sensors &>/dev/null; then
        echo -e "${BOLD}Temperature readings:${RESET}"
        sensors 2>/dev/null
        echo

        # Check for high temps
        local high_temp
        high_temp=$(sensors 2>/dev/null | grep -iE "core|cpu|package" | awk -F'[+°]' '{print $2}' | awk '$1 > 85 {print}')
        if [[ -n "$high_temp" ]]; then
            crit "CPU temperature above 85°C detected — overheating!"
            RECOMMENDATIONS+=("CPU overheating (>85°C) — clean heatsink/fan, reapply thermal paste, check case airflow")
        else
            ok "CPU temperatures appear normal"
        fi
    else
        warn "lm-sensors not installed — cannot check CPU temperature"
        RECOMMENDATIONS+=("Install lm-sensors for temperature monitoring: sudo apt install lm-sensors && sudo sensors-detect")
    fi

    # Thermal throttling
    local throttle
    throttle=$(dmesg 2>/dev/null | grep -iE "thermal|throttl|critical.*temp|emergency.*temp" | tail -10)
    if [[ -n "$throttle" ]]; then
        crit "Thermal throttling/critical temp events found:"
        echo "$throttle"
        RECOMMENDATIONS+=("Thermal throttling detected — system is overheating and slowing down to prevent damage")
    else
        ok "No thermal throttling events found"
    fi
}

# ── 8. RAM Test Recommendation ────────────────────────────────────────────────
section_ram() {
    header "MEMORY (RAM)"

    local mem_total
    mem_total=$(awk '/MemTotal/ {printf "%.1f GB", $2/1024/1024}' /proc/meminfo)
    info "Total RAM: $mem_total"

    # Check for correctable ECC errors if available
    if [[ -d /sys/devices/system/edac ]]; then
        local ecc_errors
        ecc_errors=$(find /sys/devices/system/edac -name "ce_count" -exec cat {} \; 2>/dev/null | awk '{s+=$1} END{print s}')
        if [[ "$ecc_errors" -gt 0 ]]; then
            warn "ECC correctable errors: $ecc_errors — RAM may be degrading"
            RECOMMENDATIONS+=("ECC correctable memory errors found — RAM may be failing. Run memtest86+ for full test")
        else
            ok "No ECC memory errors detected"
        fi
    fi

    local mce_ram
    mce_ram=$(dmesg 2>/dev/null | grep -iE "memory.*error|dimm|bank.*machine check|corrected.*error" | tail -10)
    if [[ -n "$mce_ram" ]]; then
        crit "Memory error events in dmesg:"
        echo "$mce_ram"
        RECOMMENDATIONS+=("Memory errors detected — run memtest86+ from bootloader to verify RAM integrity")
    else
        ok "No memory error events in dmesg"
    fi

    warn "For thorough RAM testing, boot into memtest86+ (usually available in GRUB menu)"
}

# ── 9. Crash Dumps ────────────────────────────────────────────────────────────
section_crashes() {
    header "CRASH DUMPS & CORE FILES"

    # Ubuntu apport crashes
    if [[ -d /var/crash ]]; then
        local crash_files
        crash_files=$(ls /var/crash/ 2>/dev/null)
        if [[ -n "$crash_files" ]]; then
            crit "Crash dump files found in /var/crash/:"
            ls -lh /var/crash/
            RECOMMENDATIONS+=("Crash dumps found in /var/crash/ — run: sudo apport-retrace -s /var/crash/<file>.crash to analyze")
        else
            ok "No crash dumps in /var/crash/"
        fi
    fi

    # systemd coredumps
    if command -v coredumpctl &>/dev/null; then
        local coredumps
        coredumps=$(coredumpctl list 2>/dev/null | tail -10)
        if [[ -n "$coredumps" && "$coredumps" != *"No coredumps"* ]]; then
            warn "Core dumps found:"
            echo "$coredumps"
            RECOMMENDATIONS+=("Core dumps found — analyze with: coredumpctl info and coredumpctl debug")
        else
            ok "No core dumps found"
        fi
    fi

    # kern.log
    if [[ -f /var/log/kern.log ]]; then
        local kern_crits
        kern_crits=$(grep -iE "panic|oops|bug:|call trace|bug:" /var/log/kern.log | tail -10)
        if [[ -n "$kern_crits" ]]; then
            crit "Critical kernel events in /var/log/kern.log:"
            echo "$kern_crits"
        else
            ok "No panics/oops in /var/log/kern.log"
        fi
    fi
}

# ── Summary & Recommendations ─────────────────────────────────────────────────
section_recommendations() {
    header "RECOMMENDATIONS"

    if [[ ${#RECOMMENDATIONS[@]} -eq 0 ]]; then
        ok "No critical issues found. If crashes persist, check:"
        echo "  - Run memtest86+ from GRUB to test RAM"
        echo "  - Check GPU temperature under load"
        echo "  - Review full journal: journalctl -b -1"
        echo "  - Check kernel updates: sudo apt update && sudo apt upgrade"
    else
        echo -e "${RED}${BOLD}Action items to investigate:${RESET}"
        local i=1
        for rec in "${RECOMMENDATIONS[@]}"; do
            echo -e "  ${BOLD}$i.${RESET} $rec"
            ((i++))
        done
    fi

    echo
    echo -e "${BOLD}Useful follow-up commands:${RESET}"
    echo "  journalctl -b -1 -p err        # errors from previous boot"
    echo "  journalctl -f                  # live log stream"
    echo "  sudo smartctl -a /dev/sda      # full disk SMART report"
    echo "  sudo memtester 1G 1            # quick RAM test (install: memtester)"
    echo "  sudo dmesg -T | grep -i error  # timestamped kernel errors"
}

# ── Main ──────────────────────────────────────────────────────────────────────
main() {
    echo -e "${BOLD}${CYAN}"
    echo "  ╔═══════════════════════════════════════╗"
    echo "  ║   Linux System Health & Crash Check   ║"
    echo "  ╚═══════════════════════════════════════╝"
    echo -e "${RESET}"

    check_root
    section_overview
    section_boot_history
    section_oom
    section_kernel_errors
    section_gpu
    section_disk
    section_thermal
    section_ram
    section_crashes
    section_recommendations

    echo
    echo -e "${CYAN}${BOLD}════════════════════════════════════════════${RESET}"
    echo -e "${CYAN}${BOLD}  Scan complete.${RESET}"
    echo -e "${CYAN}${BOLD}════════════════════════════════════════════${RESET}"
    echo
}

main "$@"
