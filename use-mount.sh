#!/bin/bash
set -euo pipefail

# Resolve script location
SCRIPT_DIR=$(dirname "$(realpath "$0")")

# Host-side state: survives mount/unmount and lets us clean up safely
STATE_DIR="/run/usb-mount"
STATE_FILE=""

usage()
{
    echo "Usage: $0" >&2
    echo "       {add|remove}: device_name (e.g. sdb1 or sdb). This how udev calls us" >&2
    echo "       uninstall: Prints commands to uninstall, pipe em into bash" >&2
    echo "       <no arguments>: When called with no arguments, prints installation instructions to stdout, so one install via \`$0 | bash\`." >&2
}

setup_instructions()
{
    cat <<EOF

# FIRST-TIME SETUP REQUIRED - Run these commands to enable automatic mounting:
set -x
# 1. Create the mounting service
sudo tee /etc/systemd/system/usb-mount@.service >/dev/null <<SVC_EOF
[Unit]
Description=Mount USB Drive on %i

[Service]
Type=oneshot
RemainAfterExit=true
# IMPORTANT: set the absolute path to this script (systemd does NOT expand \$PWD)
ExecStart=${SCRIPT_DIR}/$(basename "$0") add %i
ExecStop=${SCRIPT_DIR}/$(basename "$0") remove %i
SVC_EOF

# 2. Add USB detection rules
sudo tee /etc/udev/rules.d/99-local.rules >/dev/null <<UDEV_EOF
KERNEL=="sd[a-z]*", SUBSYSTEMS=="usb", ACTION=="add", RUN+="/bin/systemctl start usb-mount@%k.service"
KERNEL=="sd[a-z]*", SUBSYSTEMS=="usb", ACTION=="remove", RUN+="/bin/systemctl stop usb-mount@%k.service"
UDEV_EOF

# 3. Refresh system services
sudo udevadm control --reload-rules
sudo systemctl daemon-reload

echo "Setup complete! USB drives will now auto-mount"
EOF
    exit 1
}

uninstall_instructions()
{
    cat <<EOF

# COMPLETELY REMOVE AUTO-MOUNTING - Run these commands:
set -x
# 1. Remove systemd service
sudo rm -f /etc/systemd/system/usb-mount@.service

# 2. Remove udev rules
sudo rm -f /etc/udev/rules.d/99-local.rules

# 3. Refresh system services
sudo udevadm control --reload-rules
sudo systemctl daemon-reload

# 4. Optional: Remove mount directories (if empty)
sudo rmdir /media/* 2>/dev/null

echo "Uninstall complete! USB auto-mounting removed"
EOF
    exit 1
}

if [[ $# -eq 1 && "$1" == "uninstall" ]]; then
    uninstall_instructions
elif [[ $# -ne 2 ]]; then
    usage
    setup_instructions
    exit 1
fi

ACTION=$1
DEVBASE=$2
DEVICE="/dev/${DEVBASE}"

mkdir -p "${STATE_DIR}"
STATE_FILE="${STATE_DIR}/${DEVBASE}.mountpoint"

# See if this drive is already mounted, and if so where
# Use /proc/mounts (more reliable than /etc/mtab)
MOUNT_POINT=$(/bin/grep -E "^${DEVICE}[[:space:]]" /proc/mounts | /usr/bin/awk '{ print $2 }' || true)

is_mountpoint_in_use() {
    local mp="$1"
    /bin/grep -qE "[[:space:]]${mp}[[:space:]]" /proc/mounts
}

do_mount()
{
    if [[ -n "${MOUNT_POINT}" ]]; then
        echo "Warning: ${DEVICE} is already mounted at ${MOUNT_POINT}"
        exit 1
    fi

    # Get info for this drive: $ID_FS_LABEL, $ID_FS_UUID, and $ID_FS_TYPE
    # If blkid fails (rare), bail cleanly.
    if ! eval "$(/sbin/blkid -o udev "${DEVICE}")"; then
        echo "Error: blkid failed for ${DEVICE}"
        exit 1
    fi

    # Figure out a mount point to use
    if [[ -n "${ID_FS_LABEL:-}" ]]; then
        BASE_LABEL="${ID_FS_LABEL}"
    else
        BASE_LABEL="${DEVBASE}"
    fi

    LABEL="${BASE_LABEL}"
    SUFFIX=1

    # Find unique mount point name
    while is_mountpoint_in_use "/media/${LABEL}"; do
        LABEL="${BASE_LABEL}-${SUFFIX}"
        ((SUFFIX++))
    done

    MOUNT_POINT="/media/${LABEL}"
    echo "Mount point: ${MOUNT_POINT}"

    /bin/mkdir -p "${MOUNT_POINT}"

    # Global mount options
    OPTS="rw,relatime"

    # File system type specific mount options
    if [[ "${ID_FS_TYPE:-}" == "vfat" ]]; then
        OPTS+=",users,gid=100,umask=000,shortname=mixed,utf8=1,flush"
        echo "${MOUNT_POINT}: Adding user mount options for vfat: ${OPTS}"
    fi

    if ! /bin/mount -o "${OPTS}" "${DEVICE}" "${MOUNT_POINT}"; then
        echo "Error mounting ${DEVICE} (status = $?)"
        /bin/rm -rf "${MOUNT_POINT}"
        exit 1
    fi

    # Record where we mounted THIS DEVBASE (host-side, survives unmount)
    echo "${MOUNT_POINT}" > "${STATE_FILE}"

    echo "**** Mounted ${DEVICE} at ${MOUNT_POINT} ****"
}

cleanup_stale_managed_mountpoint()
{
    # If we have a recorded mountpoint for this device, and it is NOT mounted,
    # remove the directory even if it contains files (because those files are test leftovers).
    if [[ -f "${STATE_FILE}" ]]; then
        local mp
        mp="$(cat "${STATE_FILE}" 2>/dev/null || true)"

        # Only ever touch /media/* for safety
        if [[ -n "${mp}" && "${mp}" == /media/* ]]; then
            if ! is_mountpoint_in_use "${mp}"; then
                if [[ -d "${mp}" ]]; then
                    echo "**** Removing stale managed dir ${mp}"
                    /bin/rm -rf "${mp}"
                fi
                /bin/rm -f "${STATE_FILE}"
            fi
        fi
    fi
}

do_unmount()
{
    if [[ -z "${MOUNT_POINT}" ]]; then
        echo "Warning: ${DEVICE} is not mounted"
        # Still cleanup stale directory we previously created for this device
        cleanup_stale_managed_mountpoint
    else
        /bin/umount -l "${DEVICE}"
        echo "**** Unmounted ${DEVICE}"
        # After unmount, remove the mountpoint directory we recorded for this device
        cleanup_stale_managed_mountpoint
    fi

    # Also remove any empty orphan dirs in /media that aren't mounts
    for f in /media/* ; do
        [[ -d "$f" ]] || continue
        if ! is_mountpoint_in_use "$f"; then
            # If empty, remove
            if /usr/bin/find "$f" -maxdepth 0 -type d -empty >/dev/null 2>&1; then
                echo "**** Removing empty dir $f"
                /bin/rmdir "$f" 2>/dev/null || true
            fi
        fi
    done
}

case "${ACTION}" in
    add)
        do_mount
        ;;
    remove)
        do_unmount
        ;;
    *)
        usage
        ;;
esac
