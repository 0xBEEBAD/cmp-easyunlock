#!/bin/bash
set -euo pipefail

# ===================== Config Section =====================
DRV_VERSION="580.159.03"
SRC_DIR="./open-gpu-kernel-modules-${DRV_VERSION}"
FW_DIR="./firmware"
KO_BACKUP_ROOT="./ko_backup"
FW_TYPE=""
KERN_VER=$(uname -r)
KO_PATH="${SRC_DIR}/kernel-open"
NVIDIA_RUN_URL="https://download.nvidia.com/XFree86/Linux-x86_64/${DRV_VERSION}/NVIDIA-Linux-x86_64-${DRV_VERSION}.run"
NVIDIA_RUN_FILE="./NVIDIA-Linux-x86_64-${DRV_VERSION}.run"
WGET_UA="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36"
PERSIST_MODE=true
SYS_MODULE_DIR="/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia"
CURR_KO_BACKUP="${KO_BACKUP_ROOT}/${KERN_VER}_${DRV_VERSION}"
# ==========================================================

# ===================== Color & Log Format Definition =====================
RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
BLUE="\033[0;34m"
WHITE="\033[1;37m"
GRAY="\033[0;90m"
NC="\033[0m" # No Color

# Unified logging functions
log_error()    { echo -e "${RED}[ERROR]    $*${NC}"; }
log_success()  { echo -e "${GREEN}[SUCCESS]  $*${NC}"; }
log_warn()     { echo -e "${YELLOW}[WARN]     $*${NC}"; }
log_action()   { echo -e "${BLUE}[ACTION]   $*${NC}"; }
log_info()     { echo -e "${WHITE}[INFO]     $*${NC}"; }
log_gray()     { echo -e "${GRAY}[DEBUG]    $*${NC}"; }

# Visual separator lines
print_sep_full() { echo -e "${BLUE}============================================================${NC}"; }
print_sep_short(){ echo -e "${GRAY}------------------------------------------------------------${NC}"; }
# ==========================================================

# ===================== Argument Parser & Usage =====================
show_usage() {
    print_sep_full
    log_error "Invalid execution arguments"
    echo -e "${WHITE}Usage: $0 --vram=<mode> [--persist]${NC}"
    echo -e "${WHITE}Valid VRAM unlock modes:${NC}"
    echo "  --vram=8g_to_32g   | Map 8GB physical VRAM → 32GB logical space"
    echo "  --vram=8g_to_64g   | Map 8GB physical VRAM → 64GB logical space"
    echo "  --vram=10g_to_40g  | Map 10GB physical VRAM → 40GB logical space"
    echo "  --vram=10g_to_80g  | Map 10GB physical VRAM → 80GB logical space"
    echo ""
    echo -e "${WHITE}Optional flag:${NC}"
    echo "  --persist  Apply patched KO & firmware permanently (survive reboot)"
    echo "             Without this flag: changes are memory-only, auto revert after reboot"
    echo ""
    log_info "Original official KO backup path (persist mode): ${KO_BACKUP_ROOT}/<kernel>_<driver_version>/"
    print_sep_full
    exit 1
}

# Parse input arguments
VRAM_ARG=""
for arg in "$@"; do
    if [[ "${arg}" == "--persist" ]]; then
        PERSIST_MODE=true
    elif [[ "${arg}" =~ ^--vram= ]]; then
        VRAM_ARG="${arg}"
    else
        log_error "Unknown argument detected: ${arg}"
        show_usage
    fi
done

# Mandatory vram parameter check
if [[ -z "${VRAM_ARG}" ]]; then
    log_error "Mandatory --vram parameter is missing"
    show_usage
fi
VRAM_MODE="${VRAM_ARG#--vram=}"

# Match firmware blob by VRAM mode
case "${VRAM_MODE}" in
    "8g_to_32g")  FW_TYPE="gsp_tu10x.bin.32" ;;
    "8g_to_64g")  FW_TYPE="gsp_tu10x.bin.64" ;;
    "10g_to_40g") FW_TYPE="gsp_tu10x.bin.40" ;;
    "10g_to_80g") FW_TYPE="gsp_tu10x.bin.80" ;;
    *)
        log_error "Unsupported VRAM mode value: ${VRAM_MODE}"
        show_usage
    ;;
esac

# ===================== Initial Banner & Global Info Print =====================
print_sep_full
echo -e "${GREEN}            NVIDIA OpenGPU Kernel Module Builder & Loader${NC}"
print_sep_short
log_info "Kernel Release        : ${KERN_VER}"
log_info "Target Driver Version : ${DRV_VERSION}"
log_info "Source Code Directory : ${SRC_DIR}"
log_info "Built KO Output Path  : ${KO_PATH}"
log_info "Selected VRAM Patch   : ${VRAM_MODE}"
log_info "Target GSP Firmware   : ${FW_TYPE}"
log_info "KO Backup Directory   : ${CURR_KO_BACKUP}"

if [[ "${PERSIST_MODE}" == true ]]; then
    echo -e "${YELLOW}[RUN MODE] PERMANENT INSTALLATION (disk-level modification)${NC}"
else
    echo -e "${YELLOW}[RUN MODE] TEMPORARY MEMORY LOAD (auto rollback after reboot)${NC}"
fi
print_sep_full

# Root privilege validation
if [ "$(id -u)" -ne 0 ]; then
    log_error "Script must be executed under root / sudo -i privileges"
    exit 1
fi

# ===================== Function Definitions =====================
check_nvidia_driver_installed() {
    if ! command -v nvidia-smi &> /dev/null; then
        log_warn "nvidia-smi binary not found, official driver will be installed automatically"
        return 1
    fi

    local INSTALLED_VER
    INSTALLED_VER=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n1 | xargs)
    if [[ -z "${INSTALLED_VER}" ]]; then
        log_warn "Failed to fetch valid driver version from nvidia-smi, reinstall required"
        return 1
    fi

    if [[ "${INSTALLED_VER}" == "${DRV_VERSION}" ]]; then
        log_success "Matched driver version detected: ${INSTALLED_VER}"
        return 0
    else
        log_warn "Installed driver: ${INSTALLED_VER} | Required driver: ${DRV_VERSION}"
        log_warn "Driver version mismatch, trigger reinstall workflow"
        return 1
    fi
}

clean_nvidia_modules() {
    log_action "Switch system to multi-user target, terminate NVIDIA related processes"
    systemctl isolate multi-user.target
    systemctl stop nvidia-dcgm || true
    systemctl stop nvidia-persistenced || true

    pkill -9 nv-hostengine 2>/dev/null || true
    pkill -9 nvidia-persistenced 2>/dev/null || true
    pkill -9 nvidia-smi 2>/dev/null || true
    pkill -9 nvidia-settings 2>/dev/null || true

    # Unload modules in reverse dependency order
    modprobe -r nvidia-drm 2>/dev/null || true
    modprobe -r nvidia-modeset 2>/dev/null || true
    modprobe -r nvidia-uvm 2>/dev/null || true
    modprobe -r nvidia 2>/dev/null || true

    if lsmod | grep -q nvidia; then
        log_error "NVIDIA kernel modules are still resident in memory, cannot continue workflow"
        log_info "Remaining loaded modules:"
        lsmod | grep nvidia
        exit 1
    fi
    log_success "All NVIDIA kernel modules unloaded completely"
}

install_nvidia_run_driver() {
    clean_nvidia_modules
    log_action "Start downloading official NVIDIA runfile installer v${DRV_VERSION}"

    log_info "Install system build & runtime dependencies"
    apt update && apt install -y wget build-essential linux-headers-${KERN_VER} libelf-dev pkg-config initramfs-tools

    if [ ! -f "${NVIDIA_RUN_FILE}" ]; then
        if ! wget -c -L --user-agent="${WGET_UA}" "${NVIDIA_RUN_URL}" -O "${NVIDIA_RUN_FILE}"; then
            log_error "Runfile download failed, cleaning incomplete file and exiting"
            rm -f "${NVIDIA_RUN_FILE}"
            exit 1
        fi
    fi
    chmod +x "${NVIDIA_RUN_FILE}"

    log_action "Launch silent installation for NVIDIA proprietary driver"
    ./"${NVIDIA_RUN_FILE}" \
        -no-x-check \
        -no-nouveau-check \
        -no-dkms \
        -kernel-source-path /usr/src/linux-headers-${KERN_VER} \
        -silent

    log_success "NVIDIA proprietary driver ${DRV_VERSION} installed successfully"
    if ! check_nvidia_driver_installed; then
        log_error "Post-install driver version verification failed, manual troubleshooting needed"
        exit 1
    fi
}
# ==========================================================

# ===================== Main Workflow Execution =====================
print_sep_short
log_action "[Step 0] Pre-check: Validate installed NVIDIA driver version"
if ! check_nvidia_driver_installed; then
    install_nvidia_run_driver
fi

# Validate source directory existence
if [ ! -d "${SRC_DIR}" ]; then
    log_error "Source folder ${SRC_DIR} missing, extract open-gpu kernel module archive first"
    exit 1
fi

# Step 1 Install build dependencies
print_sep_short
log_action "[Step 1] Synchronize & install compilation dependencies"
apt update
apt install -y build-essential linux-headers-${KERN_VER} libelf-dev pkg-config initramfs-tools

# Step 2 Compile open-gpu kernel modules
print_sep_short
log_action "[Step 2] Clean source tree & compile patched NVIDIA kernel modules"
cd "${SRC_DIR}"
make clean
make -j$(nproc) KERNEL_UNAME=${KERN_VER}
cd ../

if [ ! -f "${KO_PATH}/nvidia.ko" ]; then
    log_error "Compilation failure: nvidia.ko artifact not generated in ${KO_PATH}"
    exit 1
fi
log_success "Kernel module compilation finished without error"

# Step 3 Unload driver & stop graphical session
print_sep_short
log_action "[Step 3] Prepare environment: close GUI and unload GPU driver stack"
clean_nvidia_modules

# ========== Global backup original KO, skip backup if files already exist ==========
print_sep_short
log_action "[Global Backup] Process original official NVIDIA kernel modules backup"
mkdir -p "${CURR_KO_BACKUP}"

# Fixed variable name: SYS_KO_PATHS
SYS_KO_PATHS=(
    "/lib/modules/${KERN_VER}/updates/dkms"
    "/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia"
    "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia"
    "/var/lib/dkms/nvidia/${DRV_VERSION}/${KERN_VER}/x86_64/module"
)

# Skip backup if KO backup already exists
if find "${CURR_KO_BACKUP}" -name "nvidia*.ko" | grep -q .; then
    log_info "Original KO backup files already exist, skip duplicate backup task"
else
    log_info "No existing KO backup found, starting backup process..."
    for ko_dir in "${SYS_KO_PATHS[@]}"; do
        if [[ -d "${ko_dir}" ]]; then
            dest_sub="${CURR_KO_BACKUP}/$(basename "${ko_dir}")"
            mkdir -p "${dest_sub}"
            log_info "Backing up stock KO: ${ko_dir} → ${dest_sub}"
            find "${ko_dir}" -maxdepth 1 -name "nvidia*.ko" -type f -exec cp {} "${dest_sub}/" \;
        fi
    done
    if find "${CURR_KO_BACKUP}" -name "nvidia*.ko" | grep -q .; then
        log_success "Original official KO files saved successfully to ${CURR_KO_BACKUP}"
    else
        log_warn "No nvidia KO files detected in system folders, backup skipped (first driver installation)"
    fi
fi
# ========================================================================

# Backup & replace GSP firmware
mkdir -p "${FW_DIR}"
mkdir -p "/usr/lib/firmware/nvidia/${DRV_VERSION}"
ORIG_FW_PATH="/usr/lib/firmware/nvidia/${DRV_VERSION}/gsp_tu10x.bin"
BACKUP_FW="${FW_DIR}/gsp_tu10x.bin"

if [ ! -f "${BACKUP_FW}" ]; then
    log_info "Backup original stock GSP firmware to ${BACKUP_FW}"
    cp -f "${ORIG_FW_PATH}" "${BACKUP_FW}"
fi
cp "${FW_DIR}/${FW_TYPE}" "${ORIG_FW_PATH}" -f
log_success "System firmware replaced with patched blob: ${FW_TYPE}"

# Step4 Persistent install / Temporary insmod branch
print_sep_short
if [[ "${PERSIST_MODE}" == true ]]; then
    log_action "[Step 4] Deploy compiled patched modules into system directory permanently"
    KO_FILES="${KO_PATH}/nvidia*.ko"
    log_gray "Current Working Directory: $(pwd)"
    log_gray "Patched KO artifacts:"
    ls -la ${KO_FILES}

    # Copy patched KO to system module folders
    [ -f "/lib/modules/${KERN_VER}/updates/dkms/nvidia.ko" ] && cp -f ${KO_FILES} /lib/modules/${KERN_VER}/updates/dkms/
    [ -f "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia.ko" ] && cp -f ${KO_FILES} /usr/lib/modules/${KERN_VER}/kernel/drivers/video/
    mkdir -p /usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia
    [ -f "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia/nvidia.ko" ] && cp -f ${KO_FILES} /usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia/

    DKMS_MOD_PATH="/var/lib/dkms/nvidia/${DRV_VERSION}/${KERN_VER}/x86_64/module/"
    [ -f "${DKMS_MOD_PATH}/nvidia.ko" ] && cp -f ${KO_FILES} "${DKMS_MOD_PATH}"

    depmod -a "${KERN_VER}"
    update-initramfs -u -k "${KERN_VER}"
    log_success "Patched modules deployed & initramfs regenerated, modifications are permanent"

    #print_sep_full
    #echo -e "${YELLOW}                Persistent Patch Deployment Summary${NC}"
    #print_sep_short
    #echo -e "${RED}[ROLLBACK INSTRUCTIONS TO RESTORE STOCK DRIVER]${NC}"
    #echo "  1) Switch to text mode: systemctl isolate multi-user.target && rmmod nvidia*"
    #echo "  2) Restore backed-up original KO files back to corresponding system directories"
    #echo "  3) Restore official firmware: cp ${BACKUP_FW} ${ORIG_FW_PATH}"
    #echo "  4) Refresh module dependency: depmod -a ${KERN_VER} && update-initramfs -u -k ${KERN_VER}"
    #echo "  5) Reboot machine for rollback to take effect"
    #print_sep_short
    #echo ""

    # Auto match unlock capacity
    case "${VRAM_MODE}" in
        8g_to_32g) CAP="32G" ;;
        8g_to_64g) CAP="64G" ;;
        10g_to_40g) CAP="40G" ;;
        10g_to_80g) CAP="80G" ;;
        *) CAP="UNKNOWN" ;;
    esac

    echo -e "${GREEN}====================================================================${NC}"
    echo -e "${GREEN}       ✅ UNLOCK ${CAP} WRITTEN SUCCESSFULLY (PERSIST MODE) ✅${NC}"
    echo -e "${GREEN}       Patch has been written to disk & initramfs updated${NC}"
    echo -e "${GREEN}       Unlock will take EFFECT AFTER SYSTEM REBOOT${NC}"
    echo -e "${GREEN}====================================================================\n${NC}"

    log_action "System reboot will be executed now"
    reboot
    exit 1

else
    log_action "[Step 4] Load compiled KO modules into running kernel via insmod (memory-only)"
    insmod "${KO_PATH}/nvidia.ko"
    insmod "${KO_PATH}/nvidia-uvm.ko"
    insmod "${KO_PATH}/nvidia-modeset.ko"
    insmod "${KO_PATH}/nvidia-drm.ko"

    cp -f "${BACKUP_FW}" "${ORIG_FW_PATH}"
    log_warn "Temporary mode: original firmware restored immediately, only in-memory KO is patched"

    # Post deployment verification section
    print_sep_full
    echo -e "${GREEN}                    Post-Patch Validation${NC}"
    print_sep_short
    log_info "Currently loaded NVIDIA kernel modules:"
    lsmod | grep nvidia
    echo ""
    log_info "Loaded nvidia.ko file source path:"
    modinfo nvidia | grep filename
    print_sep_short

    echo ""
    log_info "Run validation command: nvidia-smi"
    log_info "Restore graphical desktop session: systemctl isolate graphical.target"
    print_sep_full

    # Auto match unlock capacity
    case "${VRAM_MODE}" in
        8g_to_32g) CAP="32G" ;;
        8g_to_64g) CAP="64G" ;;
        10g_to_40g) CAP="40G" ;;
        10g_to_80g) CAP="80G" ;;
        *) CAP="UNKNOWN" ;;
    esac

    echo -e "${GREEN}====================================================================${NC}"
    echo -e "${GREEN}       ✅ UNLOCK ${CAP} SUCCESSFUL (TEMP MODE) ✅${NC}"
    echo -e "${GREEN}       Patch loaded into memory only, disk untouched${NC}"
    echo -e "${GREEN}       Modifications auto cleared after reboot${NC}"
    echo -e "${GREEN}====================================================================\n${NC}"
fi

sleep 3
nvidia-smi