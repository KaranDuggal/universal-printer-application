# Building and Publishing on the Ubuntu Snap Store

This guide covers everything from a fresh machine to a published snap, using the
exact commands for this project (`universal-printer`).

---

## 1. What is in this project for Snap

| File | Purpose |
|---|---|
| `snapcraft.yaml` | Snap definition: name, base, apps, plugs, bundled tools |
| `snap/gui/universal-printer.desktop` | Desktop launcher entry |
| `snap/gui/universal-printer.png` | Store / app icon |
| `snap/local/run-universal-printer` | Launcher that sets up Ghostscript and PATH |
| `pubspec.yaml` | Flutter app version (keep it in sync with the snap version) |

The snap bundles:

- the Flutter application itself,
- **Ghostscript** (`gs`),
- **poppler-utils** (`pdfinfo`, `pdfseparate`, `pdfunite`, `pdftoppm`),
- the GNOME runtime needed by the Flutter Linux app.

It is a **strictly confined** snap based on `core24`.

---

## 2. One-time setup (do this once)

All commands below are run in a normal terminal.

### 2.1 Install Snapcraft and LXD

```bash
sudo snap install snapcraft --classic
sudo snap install lxd
```

### 2.2 Initialise LXD

Snapcraft builds inside an LXD container, so LXD must be initialised:

```bash
sudo lxd init --minimal
```

### 2.3 Allow your user to use LXD

```bash
sudo usermod -aG lxd "$USER"
newgrp lxd
```

If `lxc list` still reports a permission error, log out and back in.

### 2.4 Verify

```bash
snapcraft --version
lxd --version
lxc list
```

You should see a version for each command and an empty (or existing) container
list without permission errors.

---

## 3. Build the snap

### 3.1 Go to the project

```bash
cd "/home/duggal/Documents/Default Project/myprinter"
```

### 3.2 Build

```bash
snapcraft pack
```

That is the only build command. Snapcraft will:

1. create or reuse an Ubuntu 24.04 LXD build container,
2. install build packages and build snaps,
3. download the Flutter SDK (**first build only**, ~250 MB + Dart SDK),
4. run `flutter pub get`,
5. run `flutter build linux --release`,
6. download and unpack Ghostscript and poppler-utils,
7. pack everything into a `.snap` file.

The result appears in the project folder:

```
universal-printer_1.0.0_amd64.snap
```

First build: roughly **10–20 minutes** on a normal connection.
Later builds reuse the container and are much faster.

### 3.3 Build with a log file

If the build fails, keep the full output:

```bash
snapcraft pack --verbose 2>&1 | tee /tmp/opencode/snapcraft-build.log
```

Then inspect the tail:

```bash
tail -40 /tmp/opencode/snapcraft-build.log
```

Snapcraft also writes a full log under:

```bash
ls -lt ~/.local/state/snapcraft/log/ | head
```

### 3.4 Clean the build

Remove build state and the packaging environment:

```bash
snapcraft clean
```

If a previous build left a broken LXD container behind:

```bash
lxc list --project snapcraft
lxc delete --project snapcraft <container-name> --force
```

Example:

```bash
lxc delete --project snapcraft snapcraft-universal-printer-amd64-24001183 --force
```

> Do not delete `base-instance-*` containers. They are the cached base image and
> make future builds faster.

### 3.5 Validate the YAML without building

If you changed `snapcraft.yaml`, check it parses:

```bash
snapcraft expand-extensions >/dev/null && echo "snapcraft.yaml OK"
```

---

## 4. Test the snap locally

A locally built snap is not signed by the store, so use `--dangerous`.

```bash
sudo snap install --dangerous ./universal-printer_1.0.0_amd64.snap
```

Check its interfaces:

```bash
snap connections universal-printer
```

`home` and `network` connect automatically. `removable-media` (USB drives etc.)
must be connected by hand:

```bash
sudo snap connect universal-printer:removable-media
```

Run it:

```bash
universal-printer
```

or:

```bash
snap run universal-printer
```

View logs:

```bash
snap logs universal-printer
snap logs -f universal-printer
```

Inspect the sandbox and bundled tools if something is wrong:

```bash
snap run --shell universal-printer
echo "$PATH"
echo "$GS_LIB"
"$SNAP/usr/bin/gs" --version
```

When finished testing, remove it:

```bash
sudo snap remove universal-printer
```

---

## 5. Publish to the Snap Store

Publishing requires **your own Ubuntu One account**. These commands are
interactive and must be run by you.

### 5.1 Create an account

Open:

```
https://snapcraft.io/account
```

Create or sign in to an Ubuntu One account. Enable two-factor authentication if
you have not already.

### 5.2 Log in

```bash
snapcraft login
```

Follow the prompts in the browser/terminal. Then verify:

```bash
snapcraft whoami
```

### 5.3 Register the snap name

The name must match `name:` in `snapcraft.yaml`.

```bash
snapcraft register universal-printer
```

If the name is already taken, choose another one (for example `printpilot`,
`inkline`, `pagecraft`) and update `name:` and `title:` in `snapcraft.yaml`
before registering.

### 5.4 Upload the build

Upload directly to the stable channel:

```bash
snapcraft upload ./universal-printer_1.0.0_amd64.snap --release=stable
```

Or upload to `edge` first and promote later:

```bash
snapcraft upload ./universal-printer_1.0.0_amd64.snap --release=edge
```

Check the result:

```bash
snapcraft status universal-printer
snapcraft revisions universal-printer
```

The **first** upload to `stable` may go through manual store review. Watch your
email and:

```bash
snapcraft status universal-printer
```

### 5.5 Promote a revision (if uploaded to edge/beta)

Find the revision number from `snapcraft revisions`, then:

```bash
snapcraft release universal-printer <revision> stable
```

### 5.6 Complete the store listing

Open the dashboard:

```
https://dashboard.snapcraft.io/
```

or the listing page:

```
https://snapcraft.io/universal-printer/listing
```

Fill in:

- **Summary** and **description** (already in `snapcraft.yaml`, but editable),
- **Icon** (512×512 PNG recommended; the current icon is 1024×1024 and works),
- **Screenshots** (recommended; PNG/JPEG, 16:9 looks best),
- **Primary category** (Office / Utilities),
- **License**,
- **Contact email** and optional website/source links.

If you want the license in the snap metadata too, add to `snapcraft.yaml`:

```yaml
license: MIT
```

Only add a license you actually intend to use, and add a matching `LICENSE`
file to the repository.

---

## 6. Release an update

1. Change the version in **both** files:

   `pubspec.yaml`:

   ```yaml
   version: 1.0.1+2
   ```

   `snapcraft.yaml`:

   ```yaml
   version: "1.0.1"
   ```

2. Build again:

   ```bash
   cd "/home/duggal/Documents/Default Project/myprinter"
   snapcraft pack
   ```

3. Test locally:

   ```bash
   sudo snap install --dangerous ./universal-printer_1.0.1_amd64.snap
   ```

4. Upload:

   ```bash
   snapcraft upload ./universal-printer_1.0.1_amd64.snap --release=stable
   ```

A snap version/revision cannot be reused; always increase the version.

---

## 7. Full command sequence (copy-paste)

```bash
# ---------- one-time setup ----------
sudo snap install snapcraft --classic
sudo snap install lxd
sudo lxd init --minimal
sudo usermod -aG lxd "$USER"
newgrp lxd

# ---------- build ----------
cd "/home/duggal/Documents/Default Project/myprinter"
snapcraft pack

# ---------- local test ----------
sudo snap install --dangerous ./universal-printer_1.0.0_amd64.snap
sudo snap connect universal-printer:removable-media
universal-printer
snap logs universal-printer

# ---------- publish ----------
snapcraft login
snapcraft whoami
snapcraft register universal-printer
snapcraft upload ./universal-printer_1.0.0_amd64.snap --release=stable
snapcraft status universal-printer
```

---

## 8. Troubleshooting (errors we actually hit)

### `snapcraft pack` fails with `HTTPError` / `Installing build-snaps` (no internet in the LXD container)

**Seen:** 16 Dec 2026, after a reboot / `snap.lxd.daemon` restart.

**Symptom.** `snapcraft pack` stops right after `Installing build-snaps`:

```text
Launching managed ubuntu 24.04 instance...
Starting instance
Starting snapcraft, version 9.3.0
Initializing lifecycle
Installing build-packages
Installing build-snaps
None
Detailed information: HTTPError
Failed to run snapcraft in instance
Full execution log: '~/.local/state/snapcraft/log/snapcraft-....log'
```

The full log shows the real error — snapd inside the container cannot reach the
Snap Store and returns HTTP 500 after ~40 s per retry:

```text
The http error when checking the store for gtk-common-themes is 500 (retries left 5)
...
requests.exceptions.HTTPError: 500 Server Error: Internal Server Error for url:
http+unix://%2Frun%2Fsnapd.socket/v2/find?name=gnome-46-2404
```

Sometimes it instead hangs for 60 s on `snap unset system proxy.http`.

**Cause.** This is an environment/network problem, **not a bug in the app or
`snapcraft.yaml`**. The build container has no outbound internet access:

- The host is online and the host's own `snapd` store lookups work fine.
- The container gets an IP from `lxdbr0` (e.g. `10.175.35.11`), can reach the
  bridge gateway (`10.175.35.1`, DNS works) but cannot reach any external
  address (`185.125.190.105:443`, `1.1.1.1:443`, even the LAN gateway
  `192.168.18.1` all time out).
- So LXD's forwarding/NAT path for `lxdbr0` is broken even if the masquerade
  chain appears in `nft list ruleset`. Snapcraft needs the internet in the
  container to install the build snaps (`core24`, `gnome-46-2404`,
  `gtk-common-themes`), apt build packages, and the Flutter/Dart SDK.

**Quick check (does the container have internet?).**

```bash
# start/keep a container, then test raw TCP egress from inside it
lxc --project snapcraft list
lxc --project snapcraft exec local:<container-name> -- python3 -c "
import socket
s = socket.create_connection(('185.125.190.105', 443), timeout=6)
print('external TCP OK')
"
```

`TimeoutError` means the container is cut off. Meanwhile the host works:

```bash
curl -4 -s -o /dev/null -w '%{http_code} %{time_total}s\n' --max-time 15 \
  -H 'Snap-Device-Series: 16' \
  'https://api.snapcraft.io/v2/snaps/info/core24?architecture=amd64'
# 200 ...
curl -s -o /dev/null -w '%{http_code} %{time_total}s\n' --max-time 30 \
  --unix-socket /run/snapd.socket 'http://localhost/v2/find?name=core24'
# 200 ...
```

**Fix 1 — try to repair LXD networking on the host (needs your password).**

```bash
lxc --project snapcraft stop local:<container-name>
sudo systemctl restart snap.lxd.daemon
```

Then retry `snapcraft pack --verbose`. If it still fails, inspect the rules:

```bash
sudo nft list ruleset | grep -i lxdbr0
sudo iptables -t nat -S | grep -i lxdbr0
sudo nft list chain ip filter FORWARD
```

The masquerade chain (e.g. `pstrt.lxdbr0`) and accept chain (`fwd.lxdbr0`)
must exist **and** be jumped to from `POSTROUTING`/`FORWARD`. Restarting
`docker` (`sudo systemctl restart docker`) or re-initialising LXD
(`sudo lxd init --minimal`) can also help if a firewall race removed the jump
rules.

**Fix 2 — build anyway with the bundled proxy helper (no root needed).**
This is what was used to build `1.0.2` successfully when root access was not
available in the session:

```bash
cd "/home/duggal/Documents/Default Project/myprinter"
./tool/snap-pack-via-proxy.sh --verbose
```

How it works (`tool/snap-pack-via-proxy.sh` + `tool/snap_proxy.py`):

1. Starts a small HTTP/HTTPS CONNECT proxy on the host bound to the `lxdbr0`
   gateway address (`10.175.35.1:3128`, auto-detected from `lxdbr0`; override
   with `SNAP_PROXY_GATEWAY` / `SNAP_PROXY_PORT`). Containers can reach the
   gateway even when forwarding is broken, and the host has internet.
2. Points the container's `snapd` at the proxy with
   `snap set system proxy.http=... proxy.https=...`. Snapcraft runs
   `snap unset system proxy.http/https` at startup, so the script runs a
   background watcher that re-applies the setting every second; snapd's store
   timeout is 40 s, so it wins the race.
3. Exports `http_proxy`, `https_proxy`, `HTTP_PROXY`, `HTTPS_PROXY` when
   running `snapcraft pack`, so apt, Dart pub, git and the Flutter toolchain
   inside the container also go through the proxy.
4. Stops the proxy/watcher on exit and prints the proxy log path.

It needs only `python3`, `lxc` access as your user (no `sudo`). The container
itself is left in whatever state Snapcraft leaves it; stop it manually with
`lxc --project snapcraft stop local:<container-name>` if desired.

Verify manually if needed:

```bash
# while the helper is running (or start proxy.py by hand):
lxc --project snapcraft exec local:<container-name> -- \
  snap get system proxy
lxc --project snapcraft exec local:<container-name> -- python3 -c "
import socket
s = socket.create_connection(('10.175.35.1', 3128), timeout=5)
s.sendall(b'CONNECT api.snapcraft.io:443 HTTP/1.1\r\nHost: api.snapcraft.io:443\r\n\r\n')
print(s.recv(100).split(b'\r\n')[0])
"
```

**Notes / pitfalls learnt**

- The temp scripts originally lived in `/tmp/opencode`; the reusable copies
  are now `tool/snap_proxy.py` and `tool/snap-pack-via-proxy.sh`.
- Don't use `pkill -f <pattern>` where `<pattern>` also appears in the current
  shell command line — it kills your own shell (`Killed by SIGTERM`). Use the
  script's `trap`/recorded PID instead.
- If you see `The http error ... is 500` for a random snap name each run
  (`gtk-common-themes`, `core24`, `gnome-46-2404`), that is the store lookup
  timing out, not a store outage — test from the container first.
- The snapcraft build itself was fine once the container had internet; the
  produced `universal-printer_1.0.2_amd64.snap` had the expected metadata and
  desktop entry.

### `snap-pack-via-proxy.sh` fails with `Cannot assign requested address` (proxy cannot bind)

**Seen:** 17 Dec 2026, right after a reboot.

**Symptom.** The helper exits before Snapcraft starts:

```text
Could not start proxy on 10.175.35.1:3128 (is the port already in use?)
16:49:58 listening on 10.175.35.1:3128
...
OSError: [Errno 99] Cannot assign requested address
Proxy log: /tmp/snap-proxy.XXXXXX.log
```

`ip -4 addr show lxdbr0` shows no `inet` line (or `lxdbr0` is `DOWN`), even
though `lxc network show lxdbr0` still lists `ipv4.address: 10.175.35.1/24`.

**Cause.** The LXD snap daemon is socket-activated. After a reboot it can be
inactive while the `lxdbr0` interface already exists; its IPv4 address is only
applied when something first talks to the LXD socket (for example `lxc list`
or `lxc network show`). The helper used to fall back to the hard-coded
`10.175.35.1` before LXD had configured the bridge, so Python could not bind
the proxy to that address.

**Fix (already in `tool/snap-pack-via-proxy.sh`).** The helper now:

1. detects the gateway from `ip -4 -o addr show lxdbr0`,
2. if missing, runs `lxc network show lxdbr0` to socket-activate LXD,
3. waits up to 30 seconds for the `lxdbr0` IPv4 address to appear,
4. exits with a clear message if `lxdbr0` still has no address.

Just run the helper again after LXD is up:

```bash
./tool/snap-pack-via-proxy.sh --verbose
# Packed universal-printer_1.0.12_amd64.snap
```

Manual recovery if you do not use the helper: run any `lxc` command (e.g.
`lxc list`) and confirm `ip -4 addr show lxdbr0` shows `10.175.35.1/24` before
starting `tool/snap_proxy.py`.

**Result:** `universal-printer_1.0.12_amd64.snap` (~35 MB) built successfully
with this fix on 17 Dec 2026.

### `snap "gnome-46-2404-sdk" has "install-snap" change in progress`

A previous build was interrupted and the container is stuck.

```bash
lxc list --project snapcraft
lxc delete --project snapcraft <container-name> --force
snapcraft pack
```

### `CMakeCache.txt ... is different than the directory ... where CMakeCache.txt was created`

The host `build/` folder was copied into the container with the wrong paths.
This project already prevents it with `override-build`, which runs:

```yaml
rm -rf build .dart_tool
craftctl default
```

If you build outside Snapcraft and see a similar error, run:

```bash
fvm flutter clean
```

### The app cannot find `gs`, `pdfinfo`, etc.

Those tools are inside the snap, and the launcher adds them to `PATH`:

```bash
snap run --shell universal-printer
which gs
which pdfinfo
```

### Ghostscript cannot find its fonts/initialisation files

The launcher sets `GS_LIB` to the bundled Ghostscript directories. Verify with:

```bash
snap run --shell universal-printer
echo "$GS_LIB"
```

### The app cannot reach the printer

Check that the network interface is connected:

```bash
snap connections universal-printer | grep network
```

Connect it if needed:

```bash
sudo snap connect universal-printer:network
```

### The app cannot open files from a USB drive

```bash
sudo snap connect universal-printer:removable-media
```

Files under your normal home folder are available through the `home` interface.
Hidden folders (names starting with `.`) are not.

### `permission denied` from LXD

```bash
sudo usermod -aG lxd "$USER"
newgrp lxd
```

Then log out and back in if needed.

### Build is very slow the first time

Expected. The first build downloads the Flutter SDK, the Dart SDK and the GNOME
build snaps. Later builds reuse them.

---

## 9. Changing the app icon

Two separate icons are involved:

1. **Launcher / store icon** — `snap/gui/universal-printer.png`.
   Snapcraft puts this at `meta/gui/universal-printer.png` inside the snap,
   and `snap/gui/universal-printer.desktop` points at it.
2. **Window / task-switcher icon** — set in
   `linux/runner/my_application.cc` and installed from
   `snap/icons/usr/share/icons/hicolor/<size>/apps/com.duggal.universalprinter.png`.

To change the icon:

```bash
# Replace the 512x512 launcher/store icon
cp assets/app_icon.png snap/gui/universal-printer.png

# Update the theme icons (64, 128, 256, 512)
# ...regenerate them from the same source image...

# Bump the version in both files
#   pubspec.yaml:      version: 1.0.1+2
#   snapcraft.yaml:    version: "1.0.1"

cd "/home/duggal/Documents/Default Project/myprinter"
snapcraft pack
```

Then install/upload the new revision. If the store still shows the old icon,
update it from the listing page as well — the Snap Store can cache the icon
separately from the snap file.

> The Flutter default logo appeared previously because
> `snap/gui/universal-printer.png` was still the template icon, not because the
> `assets/app_icon.png` file was being ignored.

---

## 10. Useful commands summary

```bash
snapcraft --version                 # snapcraft version
snapcraft expand-extensions         # validate snapcraft.yaml
snapcraft pack                      # build the .snap
snapcraft clean                     # remove build environment
snapcraft login                     # log in to the store
snapcraft whoami                    # show current account
snapcraft register <name>           # reserve the snap name
snapcraft upload <file.snap> --release=stable
snapcraft status <name>             # revisions and channels
snapcraft revisions <name>          # uploaded revisions
snapcraft release <name> <rev> stable
```

Local snap management:

```bash
sudo snap install --dangerous <file.snap>
snap list universal-printer
snap connections universal-printer
snap logs universal-printer
sudo snap remove universal-printer
```
