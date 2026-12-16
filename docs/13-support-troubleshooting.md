# 13. Support Troubleshooting (Staff Phone Workflow)

This page is the phone-support playbook. It is written so a staff member who
is not a Linux expert can help a customer step by step, and so staff know
exactly when to stop guessing and report a genuine bug to engineering.

The wiki is readable by staff, admins, and supers through the admin panel.
The customer does **not** need the wiki; staff read it while talking to them.

---

## Start every call with the same three things

### 1. Identify the machine in the admin panel

Open:

**https://www.radiantwavetech.com/admin/machines**

Search using whatever the customer can see:

- their **email address**,
- their **license key** (dashed or plain), or
- the **system name** shown in the app / Home footer.

The result row shows:

| Field | What it means |
|---|---|
| System | friendly system name, and whether the license is active |
| Owner | customer email |
| License key | formatted key |
| Machine ID / node | the Headscale/Tailscale node name (normally the license key) |
| Tailnet IP | private address support uses to reach the kiosk |
| State | **Online** or **Offline** in the tailnet |
| Last seen | last activation/validation timestamp |

If the customer has no machine row, or the row says **Not joined**, go to the
"Machine is offline or not on the tailnet" section below.

### 2. Ask the two basic questions

1. **"What exactly do you see on the screen right now?"** (the logo? a menu?
   text? black? a message?)
2. **"When did it start, and did anything change right before it?"** (power
   cut, Wi-Fi change, new router, moved the machine, nothing at all?)

### 3. Check the machine's last-seen/online status

- **Online** — we can inspect it remotely over the tailnet if needed.
- **Offline / last seen hours ago** — first solve power and Wi-Fi with the
  customer (next section). Don't ask them to do complicated things until we
  know the machine is powered and connected.

### If the customer reports one of these, jump straight to that section

| Customer says | Go to |
|---|---|
| "The screen is black / shows text / a login prompt" | [Black screen or text on screen](#black-screen-or-text-on-screen) |
| "It's stuck on the RadiantWave splash logo" | [Stuck on the splash screen](#stuck-on-the-splash-screen) |
| "The app is frozen / buttons do nothing / it won't respond" | [Frozen or unresponsive app](#frozen-or-unresponsive-app) |
| "Changing the volume freezes the app" | [Volume change freezes the app](#volume-change-freezes-the-app) |
| "It says my license/key/email is invalid" | [License or account messages](#license-or-account-messages) |
| "There is no sound" | [No sound](#no-sound) |
| "It won't connect to Wi-Fi / the internet is down" | [Wi-Fi or internet problems](#wi-fi-or-internet-problems) |
| "The picture is rotated / cut off / stretched / flickering" | [Display problems](#display-problems) |
| "The kiosk restarts or crashes by itself / keeps looping" | [Restarting or crashing by itself](#restarting-or-crashing-by-itself) |
| "The admin page says the machine is offline / I can't find it" | [Machine offline or not on the tailnet](#machine-offline-or-not-on-the-tailnet) |

---

## Black screen or text on screen

**What the customer may see:** a completely black display, a blinking cursor,
a text login prompt, or boot messages instead of the app.

**Ask the customer:**

- Is the screen completely black, or is there a cursor / text / logo?
- Is the machine's power light on? Do the fans spin?
- Can they try turning the display off and on, or reseating the cable?
- Are they on the correct HDMI/display input?

**First-line checks:**

1. In `/admin/machines`, is the machine **Online**? If it is offline, fix
   power/Wi-Fi first (see [Machine offline](#machine-offline-or-not-on-the-tailnet)).
2. If the customer is able to power-cycle the machine, ask them to turn it
   off, wait 10 seconds, and turn it back on while watching the screen. Does
   the RadiantWave splash appear?
3. If you have SSH access, check whether the app is running and which display
   driver it is using:

   ```bash
   ps -eo pid,cmd | grep -E 'radiantwave|cage' | grep -v grep
   tail -n 40 /home/kiosk/.local/radiantwave/log.txt
   tail -n 20 /tmp/home.log
   ```

   A healthy KMSDRM machine shows `SDL video driver: kmsdrm, renderer: opengl`
   in the app log. A machine with no app process needs a session restart; if
   you are authorized to do support changes, run:

   ```bash
   systemctl restart getty@tty1
   ```

   and ask the customer to watch the screen for 30 seconds.
4. If text/fbcon stays up after restarting getty, collect the logs and escalate
   as a possible display/boot bug (see [When to report a bug](#when-to-report-a-bug)).
   Do not ask the customer to open the case or reinstall anything yet.

---

## Stuck on the splash screen

**What the customer sees:** the RadiantWave logo stays on screen indefinitely.

**What is happening:** the startup script waits for basic network (up to
10 seconds), starts the audio init unit, waits for Plymouth to quit, then
launches the app. A long stall usually means the app failed to start or
network/TTY setup is slow.

**Ask the customer:** how long has it been on the logo? (Give it 2 minutes
after power-on before treating it as stuck.) Did it show the app at all before?

**First-line checks (SSH):**

```bash
systemctl status getty@tty1 --no-pager
journalctl -u getty@tty1 -n 60 --no-pager
cat /tmp/home.log
tail -n 60 /home/kiosk/.local/radiantwave/log.txt
ps -eo pid,cmd | grep -E 'plymouth|getty|radiantwave'
```

If you see the app is not running or failed at startup, restart the session
(`systemctl restart getty@tty1`) and ask the customer to watch. If the splash
is still there after a restart, escalate with the journal + app log excerpts.

---

## Frozen or unresponsive app

**What the customer sees:** screen still shows the app, remote/buttons don't
move the selection, menu doesn't respond, or everything is stuck.

**Ask the customer:**

- Is the screen updating at all (scrolling text/audio still moving), or is the
  whole picture frozen?
- Did it happen after a specific action (changing volume, selecting an audio
  track, changing device, opening settings, entering a license)?
- How long has it been stuck?

**First-line checks:**

1. Check `/admin/machines` to confirm the machine is still online.
2. If SSH is available, check the app process CPU/state and logs:

   ```bash
   ps -eo pid,stat,%cpu,etimes,cmd | grep radiantwave-unwrapped | grep -v grep
   tail -n 80 /home/kiosk/.local/radiantwave/log.txt
   ```

3. If the app is visibly wedged (not just a slow menu), restart the kiosk
   session so the customer can keep using it while we investigate:

   ```bash
   systemctl restart getty@tty1
   ```

   Wait 30–60 seconds; this ends the session and relaunches the app cleanly.
4. Ask the customer whether the problem comes back at the same action. If it
   does, note the exact steps and escalate as a reproducible bug.

---

## Volume change freezes the app

This was a **known bug fixed in newer RadiantWave builds** (deadlock when the
app saved the new volume setting while handling the config callback). If a
customer reports the app freezing specifically when they press LEFT/RIGHT on
Volume:

1. Check `/admin/machines` and, if possible via SSH, check which app closure is
   running:

   ```bash
   readlink -f /var/lib/radiantwave/current
   ```

   - If the path contains `radiantwave-1.19` or an older build without the fix,
     the machine is running an old app closure.
2. Trigger the live app updater (or restart after it runs) so it picks up the
   current channel app closure:

   ```bash
   systemctl start radiantwave-updater.service
   sleep 5
   readlink -f /var/lib/radiantwave/current
   ```

   The updater swaps the pointer and terminates the kiosk session; the app
   restarts on the new build within about 30 seconds. If the pointer did not
   change, check `journalctl -u radiantwave-updater.service -n 40` for manifest
   or network errors.
3. If the customer is already on the modern build and volume still freezes it,
   that is a **new bug**: capture the app version/pointer, exact action, and
   logs, and escalate it.

---

## License or account messages

**What the customer sees:** a license key/email page, "license invalid",
"license is in use on another kiosk", or they're stuck in the first-run
walkthrough.

**Ask the customer:**

- What email and license key did they enter? (Search the key/email in
  `/admin/machines` while on the call.)
- Is the license active in the admin panel? Does it have multiple-kiosk
  allowed if they are moving from an old machine?

**First-line checks:**

1. Search the key/email in `/admin/machines`. Does the license exist and show
   **License active**? Is there already a device activation/node on it?
2. If the license is inactive, fix billing/license state in the admin License
   keys page (`/admin/licenses`) before troubleshooting the kiosk.
3. If the customer replaced a machine and the license is locked to the old
   kiosk, staff with the right permission can reset/unify the activation from
   the License keys page; then ask them to re-enter the license key.
4. If the kiosk is off the tailnet because it is not provisioned, the key/email
   are also what the kiosk needs to ask the portal for an enrollment key — fix
   the license entry first and the tailnet will follow on its own timer (or
   run `systemctl restart radiantwave-tailscale-auth.service` if you have SSH
   access).

Do not ask a customer to type license keys into a support chat or ticket;
only use them for lookup and keep them out of public notes.

---

## No sound

**Ask the customer:**

- Is the volume in the app above 0%? Did they try raising it with the RIGHT
  arrow on Volume?
- Is the output device set to the TV/HDMI monitor or Built-In Speakers in the
  Audio settings page (the one that matches their physical setup)?
- Are they using HDMI audio through the display, or separate speakers?

**First-line checks (SSH):**

```bash
systemctl --user -M kiosk@ status pipewire wireplumber radiantwave-audio-init
sudo -u kiosk XDG_RUNTIME_DIR=/run/user/1000 wpctl status
tail -n 40 /home/kiosk/.local/radiantwave/log.txt
```

The app log should show the audio subsystem initialized. If the app shows the
wrong output device, ask them to pick the other device in Audio settings (this
does not require SSH). If PipeWire/WirePlumber are failed, note the failure and
restart the kiosk session; if audio hardware is missing from `wpctl status`,
collect the output and escalate it as a hardware/audio issue.

---

## Wi-Fi or internet problems

**Ask the customer:** did the Wi-Fi password/router change? Is the kiosk near
the router? Is the display showing the Wi-Fi setup step? Can their phone use
the same Wi-Fi?

**First-line checks:**

1. In `/admin/machines`, if the machine is Online, its tailnet connection works
   even if the app's Wi-Fi page is confused; the app's content may still be
   cached offline.
2. If it is Offline, the kiosk cannot be reached remotely. Walk the customer
   through the app's Wi-Fi setup page if it is shown (choose the network and
   enter the password). If the app isn't at the Wi-Fi page and is offline, a
   reboot will bring the startup walkthrough back if the kiosk is
   unprovisioned.
3. For a connected kiosk with network trouble, do not change router settings
   for them; verify with them that the 2.4/5 GHz network they expect matches
   what NetworkManager can see. If the kiosk shows a valid license and content
   it can keep running offline; re-check `/admin/machines` after a few minutes.

---

## Display problems

**Rotated, stretched, cut off, black bars, or flickering picture:**

- **Rotated / portrait layout wrong:** the Android/rotated variant currently
  uses the Wayland fallback with `wlr-randr`; a non-Android machine showing
  rotated content or an Android machine showing unrotated content is a
  configuration/display bug. Ask for a photo of what's on screen and escalate.
- **Black bars / stretched / wrong size:** the app letterboxes the design
  resolution onto the display mode. A few bars on a non-16:9 panel are expected;
  wrong mode/scaling on a normal 16:9 panel is a bug. Ask the customer not to
  change display settings (there is no desktop menu); collect the app log's
  "Requested …, window …, pixels …, render output …" line and escalate.
- **Flickering or tearing:** note whether it happens during scrolling text or
  all the time, and what display/cable is used. Check the display backend in
  the app log (`SDL video driver: kmsdrm` is the direct path). Escalate with
  the log and a short video/photo if the customer can send one.

---

## Restarting or crashing by itself

**What the customer sees:** the app disappears and reappears, the machine
reboots in a loop, or the logo flashes repeatedly.

**Ask the customer:** how often? Does it happen after an action or at idle?
Does the machine eventually reach the app?

**First-line checks (SSH):**

```bash
journalctl -u getty@tty1 -n 100 --no-pager
tail -n 100 /home/kiosk/.local/radiantwave/log.txt
journalctl -p err -b -n 80 --no-pager
uptime
cat /run/current-system/nixos-version
```

A single app crash restarts only the kiosk session (getty respawns). A full
machine reboot loop is different and more serious; capture journal excerpts
from the previous boot (`journalctl -b -1 -p err`) if available and escalate.

---

## Machine offline or not on the tailnet

**What the customer sees:** the app itself may look fine, but the admin panel
shows Offline, or support cannot reach it.

**Steps:**

1. Confirm the customer's power and Wi-Fi first; if the app works and plays
   content, the kiosk is alive locally and only the tailnet link is missing.
2. In `/admin/machines`, the row may say **Not joined**. That is normal for a
   kiosk that has not completed provisioning (email/license not yet entered)
   or one whose `radiantwave-tailscale-auth` service has not succeeded yet.
3. The kiosk retries enrollment automatically every 10 minutes. If you have
   SSH access, inspect:

   ```bash
   journalctl -u radiantwave-tailscale-auth.service -n 50 --no-pager
   systemctl status tailscaled --no-pager
   tailscale status
   ```

   A message like "waiting for license key and email" means the customer has
   not entered their email/license in the app yet — walk them through
   provisioning. A portal request failure or Headscale failure is an
   infrastructure issue; note the time and error text and escalate.
4. If the node is on the tailnet but under the wrong name, the service renames
   it on its next run (`tailscale set --hostname=…`); you can also restart
   `radiantwave-tailscale-auth.service` and recheck the admin page.

---

## Useful safe remote commands (for staff with SSH access)

Use the **Tailnet IP** from `/admin/machines` (or ask engineering for access).
Log in as root with the support key. Only use these read/restart commands;
do not reformat disks or hand-edit files.

```bash
# Is the kiosk system healthy?
hostnamectl
cat /run/current-system/nixos-version
uptime

# Is the app running, and on which display backend?
ps -eo pid,etimes,%cpu,cmd | grep -E 'radiantwave|cage|seatd' | grep -v grep
grep -E 'SDL video driver|RenderPresent|Error|FATAL' \
  /home/kiosk/.local/radiantwave/log.txt | tail -20
tail -n 30 /tmp/home.log

# Which app closure is live?
readlink -f /var/lib/radiantwave/current

# Restart only the kiosk session (safe; relaunches the app)
systemctl restart getty@tty1

# Check/force app and OS update timers
systemctl start radiantwave-updater.service
journalctl -u radiantwave-updater.service -n 30 --no-pager
systemctl start nixos-upgrade.service
journalctl -u nixos-upgrade.service -n 30 --no-pager

# Check tailnet and enrollment
tailscale status
journalctl -u radiantwave-tailscale-auth.service -n 40 --no-pager
```

If SSH is unavailable, support should use `/admin/machines` and guide the
customer through power-cycling or using the app UI. Never ask a customer to
remove the case, run commands, or reinstall an image.

---

## When to report a bug

Escalate to engineering when:

- the customer is on a current image/app and the issue reproduces after a
  clean `systemctl restart getty@tty1`,
- a safe check shows a real error (app crash, display error, failed audio,
  Tailscale enrollment failure) rather than a setup mistake,
- the problem affects multiple customers/machines, or
- it is a data/integrity concern (database, updates not applying, wrong
  license state).

**Not bugs (solve with normal support):** wrong Wi-Fi password, license
expired/inactive, customer entered the wrong email/key, display cable/power
issue, customer expecting a different output device than the one selected.

### What to capture before reporting

A good bug report includes:

- customer email + license key (for engineering lookup; do not post publicly),
- system name, machine/tailnet node name and tailnet IP from `/admin/machines`,
- what the customer saw, when it started, and exact steps to reproduce,
- app closure path (`readlink -f /var/lib/radiantwave/current`),
- OS revision/image (from `/run/current-system/nixos-version` and the
  admin page's machine data),
- relevant log excerpts (`log.txt`, `/tmp/home.log`, journal lines above),
- what was already tried and the result (for example, restarting getty).

### Staff bug-report feature

A built-in "Report a bug" workflow in the admin panel (filling a structured
form with the fields above and attaching logs) is a planned feature. Until it
is built, send those fields to the engineering/support escalation channel.
Do not create customer-visible tickets from the kiosk itself.

---

## Quick escalation checklist

- [ ] Found machine in `/admin/machines` (email/key/node/IP captured)
- [ ] Followed the relevant problem section
- [ ] Confirmed not a customer setup/licence/network mistake
- [ ] Restarted kiosk session only if appropriate
- [ ] Collected logs, app pointer, OS version, reproduction steps
- [ ] Escalated with the bug-report template; told the customer what happens
      next
