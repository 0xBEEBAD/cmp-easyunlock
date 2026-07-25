#!/bin/bash
set -euo pipefail

DRV_VERSION="580.159.03"
FW_DIR="./firmware"
FW_TYPE="gsp_tu10x.bin"
KERN_VER=$(uname -r)
KO_BACKUP_ROOT="./ko_backup"
CURR_KO_BACKUP="${KO_BACKUP_ROOT}/${KERN_VER}_${DRV_VERSION}"

# Original firmware file path
ORIG_FW_PATH="/usr/lib/firmware/nvidia/${DRV_VERSION}/gsp_tu10x.bin"
BACKUP_FW="${FW_DIR}/gsp_tu10x.bin"

# KO system target directories (match original patch install paths)
SYS_KO_TARGETS=(
    "/lib/modules/${KERN_VER}/updates/dkms"
    "/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia"
    "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia"
    "/var/lib/dkms/nvidia/${DRV_VERSION}/${KERN_VER}/x86_64/module"
)

# Switch to text mode & kill nvidia related processes
systemctl isolate multi-user.target
systemctl stop nvidia-dcgm || true
systemctl stop nvidia-persistenced || true

pkill -9 nv-hostengine 2>/dev/null || true
pkill -9 nvidia-persistenced 2>/dev/null || true
pkill -9 nvidia-smi 2>/dev/null || true

# Unload nvidia kernel modules
rmmod nvidia_uvm 2>/dev/null || true
rmmod nvidia_drm 2>/dev/null || true
rmmod nvidia_modeset 2>/dev/null || true
rmmod nvidia 2>/dev/null || true

# 1. Restore original firmware
if [ -f "${BACKUP_FW}" ]; then
    cp -f "${BACKUP_FW}" "${ORIG_FW_PATH}"
    echo "[OK] Stock firmware restored"
else
    echo "[WARN] Firmware backup file missing, skip firmware recovery"
fi

# 2. Restore backed-up original nvidia ko files to system directories
if [ -d "${CURR_KO_BACKUP}" ]; then
    echo "[INFO] Start restoring original official KO files from ${CURR_KO_BACKUP}"
    for target_dir in "${SYS_KO_TARGETS[@]}"; do
        subdir_name=$(basename "${target_dir}")
        backup_subdir="${CURR_KO_BACKUP}/${subdir_name}"
        if [ -d "${backup_subdir}" ]; then
            mkdir -p "${target_dir}"
            cp -f "${backup_subdir}/nvidia"*.ko "${target_dir}/" 2>/dev/null || true
            echo "[OK] Restored KO to ${target_dir}"
        fi
    done
else
    echo "[WARN] KO backup folder ${CURR_KO_BACKUP} does not exist"
fi

# Refresh module dependency & initramfs, no manual modprobe
depmod -a "${KERN_VER}"
update-initramfs -u -k "${KERN_VER}"
echo "[OK] depmod & initramfs updated successfully"

echo "Wait 5 seconds, system will reboot automatically to load stock driver"
sleep 5
reboot