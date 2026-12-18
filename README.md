# T3 KDE Widget

A KDE Plasma 6 panel widget that opens [T3 Code](https://t3.codes) in a popup: your
projects on the left, the selected thread in the middle, model switching, approvals,
diffs — the full T3 interface, not a separate chat client.

The popup embeds T3's own web app, served by the T3 server on your machine, so it
stays in sync with the desktop app and gets every T3 feature without any porting.

## Install

```sh
kpackagetool6 -t Plasma/Applet -i plasmoid
# update an installed copy:
kpackagetool6 -t Plasma/Applet -u plasmoid
```

Then right-click the panel → *Add Widgets…* → search for **T3 Mini**.

Needs Plasma 6 with QtWebEngine for QML (`qt6-webengine`), Python 3, `kdialog`, and
T3 Code installed with its `t3` command at `~/.t3/bin/t3` (the desktop app writes it).

## How it works

- **Finding the server.** The widget reads `~/.t3/userdata/server-runtime.json`, so
  it follows T3 if the port changes. A fixed address can be set in the settings.
- **Signing in.** On first open the page has no session, so the widget mints a
  two-minute pairing link with `t3 auth pairing create` and opens it. It then shows
  up as "Plasma widget" in T3's connections list. The session cookie lives in the
  widget's own browser profile (`~/.local/share/plasmashell/QtWebEngine/t3mini`), so
  it survives Plasma restarts. *Pair Again* in the right-click menu redoes this.
- **Links** to other sites open in your normal browser. Clipboard, notifications and
  microphone access are granted to the T3 page only.
- **Memory.** Hiding the popup frees nothing, since Plasma keeps popups alive. After
  the popup has been closed for 10 minutes (configurable, or never) the page is
  destroyed, handing back its renderer process (~250 MB); *Close and Free Memory*
  does it at once. Reopening reloads the thread you were on. Qt's browser core stays
  in plasmashell until it restarts.

## Background server

When T3 Code isn't running, opening the widget starts T3's server in the background
(`t3 serve` on 127.0.0.1, as the `t3mini-server` systemd user unit) so the widget
works without the app window. Turn this off in the settings if you prefer to open
the app yourself.

Only one server may own `~/.t3`, and the desktop app quits with "This T3 home is
unavailable" if another one does. So the app has to be opened through the widget's
handoff, which:

1. lists threads running on the background server, and if there are any asks:
   *"A thread is running, it must first be interrupted or finish."* —
   **Interrupt** or **Cancel**;
2. interrupts them (the same `thread.stop` command as T3's Stop button) and waits
   for them to settle;
3. stops the background server, waits for it to release `~/.t3`, and starts the app.

The widget then reconnects to the app's server on its own: same port, same data,
same session.

*Open T3 Code App* in the widget's menu goes through the handoff. To make the app
menu and dock do the same, install the launcher shim and point T3's launcher at it:

```sh
install -m 755 plasmoid/contents/code/t3-open ~/.local/bin/t3-open
sed -i "s|^Exec=.*|Exec=$HOME/.local/bin/t3-open %U|" ~/.local/share/applications/t3code.desktop
```

The shim falls back to starting the AppImage directly if the widget is removed.
Reinstalling or updating the AppImage integration may rewrite `t3code.desktop`;
rerun the `sed` line if the dock stops asking. `t3code://` links bypass the launcher.

*Stop Background Server* in the right-click menu stops it with the same check.

The helper is [`plasmoid/contents/code/t3mini.py`](plasmoid/contents/code/t3mini.py)
(standard library only). It authenticates with a two-minute bearer token from
`t3 auth session issue` and speaks T3's JSON RPC over its `/ws` WebSocket. It logs
to `~/.local/state/t3mini/t3mini.log`.

```sh
python3 plasmoid/contents/code/t3mini.py status    # who owns ~/.t3: none, app, headless
python3 plasmoid/contents/code/t3mini.py running   # threads running right now
```

## Theme

[`theme/breeze-teal.json`](theme/breeze-teal.json) is a T3 theme matching KDE's
Breeze Dark with a teal accent (`#00d3b8`), Open Sans and JetBrains Mono. T3 themes
apply server-wide, so it restyles the desktop app as well. Ask an agent in T3 to
apply it, or put it in `~/.t3/userdata/themes/` and choose it in T3's settings.

## Settings

| Setting | Default |
|---|---|
| Popup width / height | automatic: three quarters of the screen height, 47% of that wide (Plasma remembers a size you drag the popup to) |
| Zoom | 90% |
| Open against the nearest screen edge | on |
| Keep open when clicking elsewhere | off (also in the right-click menu) |
| Free memory after closed for | 10 minutes (0 = never) |
| Start T3 in the background when it isn't running | on |
| Server | automatic |
| `t3` command | `~/.t3/bin/t3` |

A global shortcut can be bound in the widget's standard *Keyboard Shortcuts* page.

## Licence

MIT
