# Karaoke box profile

Install the same USCE build used on a desktop. `usce --karaoke-box` starts the
game fullscreen, enables Local Remote for that run, and shows the player room
QR at the main menu. The QR popup also offers owner pairing. The flag does
not change the saved fullscreen or Local Remote preferences.

The example `usce-karaoke-box.service` is for a dedicated Linux machine with
SDL2's KMSDRM driver and a working `/dev/tty1`. Install it as a system unit only
after verifying the machine can run USCE in direct-display mode. Adjust the
unprivileged `karaoke` account, executable path, and device groups to match the
image. The service restarts the game if it crashes. On an ordinary desktop,
start USCE normally or pass `--karaoke-box` directly; the service is optional.

Use Ethernet or provision Wi-Fi through the operating system before launching
the game. The service requires no NetworkManager privileges. First-boot Wi-Fi
provisioning is a separate appliance step; it is not part of the desktop app.
