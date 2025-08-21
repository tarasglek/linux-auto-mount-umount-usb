Usage: ./use-mount.sh {add|remove} device_name (e.g. sdb1 or sdb)
       ./use-mount.sh uninstall

# FIRST-TIME SETUP REQUIRED - Run these commands to enable automatic mounting:

# 1. Create the mounting service
sudo tee /etc/systemd/system/usb-mount@.service >/dev/null <<SVC_EOF
[Unit]
Description=Mount USB Drive on %i

[Service]
Type=oneshot
RemainAfterExit=true
ExecStart=/home/taras/Documents/linux-auto-mount-umount-usb/use-mount.sh add %i
ExecStop=/home/taras/Documents/linux-auto-mount-umount-usb/use-mount.sh remove %i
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
