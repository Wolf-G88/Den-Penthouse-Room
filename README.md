# Den Penthouse Room

A lean desktop for Linux by Wolf Tech, written in Zig. It is made to stand in
for KDE Plasma: panel, start menu, widgets, notifications, settings, sound,
network, screens. It starts nothing you did not ask for.

This is version 0.1.13. It is young: please keep your present desktop installed
while you try it. [What each version changed](pkg/changelog).

## Install

On Debian 13 or later, or Ubuntu 24.04 or later:

    sudo apt install "./Den Penthouse Room.deb"

Log out. On the login screen, choose **Den Penthouse Room** where the desktop
is picked, then log in. To go back, log out and pick the other one.

[Den Penthouse](https://github.com/Wolf-G88/Den-Penthouse) is its file manager
and opens with Meta+E.

## Good to know

| Keys | |
|---|---|
| Meta (the Windows key) | Start menu |
| Meta+E, Meta+Enter | Den Penthouse, terminal |
| Meta+1 to 6 | Go to a desktop (with Shift: send the window there) |
| Meta+Tab | All desktops on one wall |
| Alt+Tab | Switch windows |
| Meta+arrows | Snap |
| Print, Shift+Print | Screenshot, of an area |
| Meta+V | Clipboard history |
| Ctrl+Shift+Esc, Ctrl+Alt+Esc | Task manager |
| Meta+L, Ctrl+Alt+Delete | Lock, power |
| Ctrl+Alt+Backspace | Restart the shell. No window closes. |

Drag an edge of a widget, the panel, the start menu or a window to resize it.
Ctrl and the mouse wheel resize the desktop icons. Every other size is under
Settings, Sizes.

Windows of one program share a button on the panel. Drag buttons, and the icons
by the clock, into any order. Drop an icon by the clock on the small arrow to
put it away, and drag it out of the arrow's window to have it back. Settings,
Panel has all of these choices, and can switch icons off.

A screenshot asks for its name, format (PNG, JPEG or BMP) and folder. Enter
saves it; Esc only copies it. Settings, Desktop can save without asking.

Programs made for Wayland and for X11 run side by side, each in its own way.
Files and text can be copied and dragged from one kind to the other. While you
drag something, hold it over a button on the panel and that window comes to the
front, so you can drop it there.

Right-click an empty spot of the panel for the task manager. It opens
[Den Task Manager](https://github.com/Wolf-G88/Den-Task-Manager); Settings,
Programs can name another.

Right-click an icon on the desktop to open it with another program, copy it,
rename it or move it to the trash. The trash has Empty trash.

There are 6 desktops to begin with. Settings, Desktop goes from 1 to 12.

The lock screen shows the Wolf Tech logo. Settings, Programs can choose another
picture. The speaker and microphone levels you had at logout come back at login.

Title bars have three buttons: minimize, maximize or restore, and close. A
double click on a title bar does the same as the middle one.

Everything can be changed in Settings, or by hand in `~/.config/den-room`:
`room.conf`, `shortcuts.conf`, `themes/*.theme`. Changes apply when you save.
`den-room check` names mistakes. A line with a mistake is skipped; it can never
keep you from logging in.

## If something goes wrong

- The shell (everything around the windows) is a program of its own. If it
  stops it is back in a moment, and your windows and tabs were never touched.
- If the window manager itself stops, it starts again, but the programs that
  were open are closed. After a second time it uses built-in settings and no
  graphics card, and after a fifth you are back at the login screen.
- What happened is written in `~/.local/state/den-room/log`.

NVIDIA cards need `nvidia-drm.modeset=1`, as every Wayland desktop does.

## Build

Needs Zig 0.15.2 and, on Debian or Ubuntu:

    sudo apt install meson ninja-build pkg-config libwayland-dev libdrm-dev \
      libxkbcommon-dev libpixman-1-dev libegl-dev libgles-dev libgbm-dev \
      libudev-dev libseat-dev libinput-dev hwdata libexpat1-dev libffi-dev libxml2-dev \
      libxcb1-dev libxcb-composite0-dev libxcb-ewmh-dev libxcb-icccm4-dev \
      libxcb-render0-dev libxcb-res0-dev libxcb-xfixes0-dev
    zig build            # zig-out/bin
    zig build test
    pkg/make.sh          # dist/*.deb

wlroots and libdisplay-info are built in from `vendor/`.

## Licence

MIT, except the Wolf Tech name and logo (`pkg/wolf-tech.jpg`), which belong to
Wolf Tech. What others wrote is named in `pkg/copyright`.
