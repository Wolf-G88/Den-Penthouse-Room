# Den Penthouse Room

A lean desktop for Linux by Wolf Tech, written in Zig. It is made to stand in
for KDE Plasma: panel, start menu, widgets, notifications, settings, sound,
network, screens. It starts nothing you did not ask for.

This is version 0.1.24. It is young: please keep your present desktop installed
while you try it. [What each version changed](pkg/changelog).

## Install

For 64-bit Intel and AMD PCs with Debian 13 or later, or Ubuntu 24.04 or later.
Add the repository once, then install and update in Discover or with apt.

```sh
sudo mkdir -p /etc/apt/keyrings
sudo wget -O /etc/apt/keyrings/den-penthouse-room.gpg https://wolf-g88.github.io/Den-Penthouse-Room/den-penthouse-room.gpg
sudo wget -O /etc/apt/sources.list.d/den-penthouse-room.sources https://wolf-g88.github.io/Den-Penthouse-Room/den-penthouse-room.sources
sudo apt update
sudo apt install den-penthouse-room
```

Or without the repository, and so without updates: **[download the package](https://github.com/Wolf-G88/Den-Penthouse-Room/raw/download/den-penthouse-room_amd64.deb)**
(about 1 MB), then, in the folder it was saved to:

    sudo apt install ./den-penthouse-room_amd64.deb

NVIDIA cards need `nvidia-drm.modeset=1`, as every Wayland desktop does. If
`sudo cat /sys/module/nvidia_drm/parameters/modeset` says N, turn that on first.

Log out. On the login screen, choose **Den Penthouse Room** where the desktop
is picked, then log in. To go back, log out and pick the other one.

[Den Penthouse](https://github.com/Wolf-G88/Den-Penthouse) is its file manager
and opens with Meta+E.

To remove it: `sudo apt remove den-penthouse-room`. An update takes effect when
you log out and back in.

## What it is

A complete desktop, not a theme or a panel on top of another one. It has its own
window manager and compositor and does not use KWin. It has no file indexer, no
telemetry and no forced autostart.

**Windows and desktops**
- 6 desktops, or any number from 1 to 12, and an overview with all of them on
  one wall
- Alt+Tab with live previews, snapping, resizing from every edge

**Panel and start menu**
- Panel at the top or the bottom: pinned programs, open windows, tray, clock,
  desktops
- Windows of one program share a button, or each has its own; drag them into any
  order, left or center
- Icons by the clock can be shown, tucked behind an arrow, or switched off
- Start menu sorted into kinds; its search finds programs and settings
- Every item, program and title bar has a right-click menu of its own

**Desktop**
- Icons and widgets stay where you put them
- Choose several icons with a frame or Ctrl; drop them on folders, the trash or
  into programs
- Widgets: clock, system, a bar for each processor core, memory, disk, network
  speed
- AI usage widget: how much of your Claude, ChatGPT Codex and GitHub Copilot
  plans is used. It asks the programs you have signed in to, only the ones you
  allow, every 5, 10 or 30 minutes

**System**
- Notifications with do not disturb, clipboard history, screenshots of the
  screen, a window or an area
- Sound (past 100% if you switch that on), Wi-Fi, Bluetooth, brightness, battery,
  night light
- Power: what the power button, the sleep button and closing the lid do, plugged
  in and on battery
- Display scaling and several monitors, side by side or showing the same. A new
  resolution goes back by itself unless you keep it
- Logging out and shutting down let programs ask about unsaved work first
- Screen sharing, and remote control for programs that use the standard desktop
  portal, such as one for a VR headset. A question opens first
- Live pictures of single windows for such programs, also of windows that are
  covered, minimized or on another desktop. A question opens first here too
- Startup programs, default programs and keyboard layouts, chosen from lists
- Screensaver, automatic lock and lock before sleep, all off until you want them
- Magnifier, sticky keys and starting the Orca screen reader
- Lock screen with a picture of your choice; login without a password if you
  want it

**Yours to change**
- Every size: icons, labels, panel, tray, widgets, start menu, title bars,
  borders, text, pop-ups. It changes as you set it.
- Theme, font, icons and wallpaper, each on its own. Three themes are built in.
- Any picture from any folder as the background: JPEG, PNG, WebP, AVIF, HEIC,
  JPEG XL, TIFF, SVG, GIF and BMP
- Settings, shortcuts and themes are plain text. A theme can only set colors; it
  can't run code.

**How it is built**
- About 22,600 lines of Zig on top of [wlroots](https://gitlab.freedesktop.org/wlroots/wlroots) 0.19.2,
  the C library that handles the low-level Wayland, graphics and input work
- Two programs: `den-room` manages screens, windows and shortcuts;
  `den-room-shell` draws everything around the windows
- NetworkManager, BlueZ, swaylock and other standard Linux tools do their usual
  jobs

**Not there yet**
- Touchpad gestures, touch screens and VR headsets have code, but nobody has
  tried them on real hardware
- Sharing one window instead of the whole screen, and other languages than
  English
- A screen reader can read programs, but not yet the desktop's own panel and
  settings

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
| Meta+Space | Next keyboard layout |
| Meta+plus, minus, 0 | Magnifier: closer, further away, off |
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
Other programs can name another.

Right-click an icon on the desktop to open it with another program, once or
always, copy it, rename it or move it to the trash. The trash has Empty trash.

Plugged in, closing a laptop only switches its screen off and everything keeps
running; on battery it sleeps. Settings, Power changes that.

There are 6 desktops to begin with. Settings, Desktop goes from 1 to 12.

The lock screen shows the Wolf Tech logo. Settings, Other programs can choose another
picture. The speaker and microphone levels you had at logout come back at login.

Title bars have three buttons: minimize, maximize or restore, and close. A
double click on a title bar does the same as the middle one.

A program that wants to see the screen and use the mouse and keyboard has to be
allowed first. Settings, Remote control lists the ones that needn't ask again and
takes that back. While a program is in control a red sign stands on the panel; click
it to stop the program.

A program can also show single windows, each on its own, such as around you in a VR
headset. It has to be allowed first as well, and is on the same page. "Don't allow"
counts until that program is started again.

Nothing starts at login by itself. Settings, Startup has the list, and shows the
programs that asked to be on it.

Everything can be changed in Settings, or by hand in `~/.config/den-room`:
`room.conf`, `shortcuts.conf`, `themes/*.theme`. Changes apply when you save.
`den-room check` names mistakes. A line with a mistake is skipped; it can never
keep you from logging in.

## For programs that show single windows

Live pictures of one window come through the usual Wayland protocols:
`ext-foreign-toplevel-list-v1` lists the windows,
`ext_foreign_toplevel_image_capture_source_manager_v1` makes a source from one, and
`ext-image-copy-capture-v1` hands out the frames.

- The first session of a program opens a question. Until it is answered no frame
  comes; `stopped` means no, or that the window closed (its handle then says `closed`).
- A picture is the inside of the window without Room's title bar, in real pixels
  (size times the screen's scale), with menus that are open, cut at the window's edge.
  The mouse is not in it.
- It goes on while the window is covered, on another desktop or minimized, and while
  the screens are off. It stands still while the screen is locked.

Where the windows are is said on the socket named by `$DEN_ROOM_SOCKET`. Write
`places` for once, or `watch-places` to hear of every change:

    begin-places
    desktop CURRENT COUNT
    place ID CAPTURE DESKTOP FLAGS X Y W H FX FY FW FH
    end-places

`ID` is the number `focus ID` and the other commands take, `CAPTURE` the window's
`identifier` in ext-foreign-toplevel-list. `X Y W H` is what the picture shows,
`FX FY FW FH` the window with its frame, both in the same units as `screen` lines.
`FLAGS` ends with a dot: `f` focused, `m` minimized, `u` wants attention, `x`
maximized, `a` always on top, `w` whole screen.

## On systems without systemd, such as ZigOS

Restart, shut down, sleep, brightness, the power button and the lid use systemd or
elogind where they are. Without them Room does it itself, if it runs as root.

A system can set defaults for everyone in `/usr/share/den-room/defaults.conf`, and
whoever looks after a computer in `/etc/den-room/room.conf`. Both are written like
`room.conf`, and the user's own lines win. `start` lines count only in the user's own
file. These settings are meant for such systems:

| Setting | |
|---|---|
| `system.restart`, `system.shut_down`, `system.sleep`, `system.hibernate` | Commands to use instead |
| `system.wifi` | A command for Wi-Fi, see below |
| `system.network` | A program with the system's own network window |

### Wi-Fi without NetworkManager

Room runs the command in `system.wifi` with one of these words. Anything but 0 at the
end means it did not work, and the last line it printed is shown.

| Word | What it does |
|---|---|
| `status` | Prints `on`, `off`, or `none` without an adapter. Quick |
| `list` | One line per network: `*` if connected or `-`, signal in percent, `lock` or `open`, name; tabs between |
| `scan` | Looks for networks again |
| `known NAME` | Connects with a saved password; fails at once if there is none |
| `connect NAME` | Connects and saves; the password is the first line it reads, empty for none |
| `disconnect`, `on`, `off` | |

`pkg/zigos` has such a command for ZigOS, its defaults, and `install.sh`, which puts a
built Room into the folder ZigOS makes its image from.

`den-room-session` ends with 0 after logging out and with 1 when it gave up after five
crashes, so that whatever started it can offer another desktop.

## If something goes wrong

- The shell (everything around the windows) is a program of its own. If it
  stops it is back in a moment, and your windows and tabs were never touched.
- If the window manager itself stops, it starts again, but the programs that
  were open are closed. After a second time it uses built-in settings and no
  graphics card, and after a fifth you are back at the login screen.
- What happened is written in `~/.local/state/den-room/log`.

## Build

Needs Zig 0.15.2 and, on Debian or Ubuntu:

    sudo apt install meson ninja-build pkg-config libwayland-dev libdrm-dev \
      libxkbcommon-dev libpixman-1-dev libegl-dev libgles-dev libgbm-dev \
      libudev-dev libseat-dev libinput-dev hwdata libexpat1-dev libffi-dev libxml2-dev \
      libxcb1-dev libxcb-composite0-dev libxcb-ewmh-dev libxcb-icccm4-dev \
      libxcb-render0-dev libxcb-res0-dev libxcb-xfixes0-dev wayland-protocols xwayland
    zig build            # zig-out/bin
    zig build test
    pkg/make.sh          # dist/*.deb

wlroots and libdisplay-info are built in from `vendor/`.

## Licence

MIT, except the Wolf Tech name and logo (`pkg/wolf-tech.jpg`, `pkg/icons`), which belong to
Wolf Tech. What others wrote is named in `pkg/copyright`.
