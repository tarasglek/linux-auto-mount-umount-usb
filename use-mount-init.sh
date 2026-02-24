#!/usr/bin/env bash
set -euo pipefail

# usb-automount-installer.sh
# Installs/uninstalls:
#  - /etc/systemd/system/usb-mount@.service
#  - /etc/udev/rules.d/99-local.rules
#
# It supports:
#  - normal USB sticks (filesystem on /dev/sdX1 etc)
#  - "superfloppy" devices (filesystem directly on /dev/sdX, e.g. FAT12 on /dev/sda)

usage() {
  cat <<'EOF'
Usage:
  sudo ./usb-automount-installer.sh install /ABSOLUTE/PATH/TO/use-mount.sh
  sudo ./usb-automount-installer.sh uninstall

Notes:
  - The path to use-mount.sh MUST be absolute.
  - This installer also auto-fixes a common typo: "esacß" -> "esac" inside use-mount.sh (if present).
EOF
}

need_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Please run as root (use sudo)." >&2
    exit 1
  fi
}

install_all() {
  local script_path="$1"

  if [[ "${script_path:0:1}" != "/" ]]; then
    echo "ERROR: Script path must be absolute, got: ${script_path}" >&2
    exit 1
  fi
  if [[ ! -f "$script_path" ]]; then
    echo "ERROR: File not found: ${script_path}" >&2
    exit 1
  fi

  # Ensure executable
  chmod +x "$script_path"

  # Fix the bash syntax issue if it exists (esacß -> esac)
  # (safe to run even if not present)
  sed -i 's/esacß/esac/g' "$script_path"

  # 1) systemd service (absolute path, no $PWD)
  cat > /etc/systemd/system/usb-mount@.service <<EOF
[Unit]
Description=Mount USB device %i

[Service]
Type=oneshot
RemainAfterExit=true
ExecStart=${script_path} add %i
ExecStop=${script_path} remove %i
EOF

  # 2) udev rules:
  # - DEVTYPE=="partition" mounts /dev/sdX1 etc
  # - DEVTYPE=="disk" mounts /dev/sdX if the filesystem is directly on the disk (superfloppy)
  cat > /etc/udev/rules.d/99-local.rules <<'EOF'
# Normal case: partitions like sdb1, sdc2...
KERNEL=="sd[a-z][0-9]*", SUBSYSTEMS=="usb", ENV{DEVTYPE}=="partition", ACTION=="add", RUN+="/bin/systemctl start usb-mount@%k.service"
KERNEL=="sd[a-z][0-9]*", SUBSYSTEMS=="usb", ENV{DEVTYPE}=="partition", ACTION=="remove", RUN+="/bin/systemctl stop usb-mount@%k.service"

# Superfloppy case: filesystem directly on disk like sda (no sda1)
KERNEL=="sd[a-z]", SUBSYSTEMS=="usb", ENV{DEVTYPE}=="disk", ACTION=="add", RUN+="/bin/systemctl start usb-mount@%k.service"
KERNEL=="sd[a-z]", SUBSYSTEMS=="usb", ENV{DEVTYPE}=="disk", ACTION=="remove", RUN+="/bin/systemctl stop usb-mount@%k.service"
EOF

  # 3) reload
  udevadm control --reload-rules
  systemctl daemon-reload

  echo "Installed!"
  echo "Now unplug and replug your USB device, then check:"
  echo "  ls /media"
  echo "  mount | grep /media"
}

uninstall_all() {
  rm -f /etc/systemd/system/usb-mount@.service
  rm -f /etc/udev/rules.d/99-local.rules
  udevadm control --reload-rules
  systemctl daemon-reload
  echo "Uninstalled!"
}

main() {
  need_root

  if [[ $# -lt 1 ]]; then
    usage
    exit 1
  fi

  case "$1" in
    install)
      if [[ $# -ne 2 ]]; then
        usage
        exit 1
      fi
      install_all "$2"
      ;;
    uninstall)
      uninstall_all
      ;;
    *)
      usage
      exit 1
      ;;
  esac
}

main "$@"