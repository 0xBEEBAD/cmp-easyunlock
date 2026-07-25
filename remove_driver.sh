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

nvidia-uninstall --no-questions

KERN_VER=$(uname -r)
DRV_VERSION="580.159.03"

[ -f "/lib/modules/${KERN_VER}/updates/dkms/nvidia.ko" ] && rm -f /lib/modules/${KERN_VER}/updates/dkms/nvidia*.ko
[ -f "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia.ko" ] && rm -f /usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia*.ko
[ -f "/usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia/nvidia.ko" ] && rm -f /usr/lib/modules/${KERN_VER}/kernel/drivers/video/nvidia/nvidia*.ko
[ -f "/var/lib/dkms/nvidia/${DRV_VERSION}/${KERN_VER}/x86_64/module/nvidia.ko" ] && rm -f /var/lib/dkms/nvidia/${DRV_VERSION}/${KERN_VER}/x86_64/module/nvidia*.ko
[ -f "/usr/lib/firmware/nvidia/${DRV_VERSION}/*.bin" ] && rm -f /usr/lib/firmware/nvidia/${DRV_VERSION}/*.bin

[ -d "./ko_backup" ] && rm -rf ./ko_backup
