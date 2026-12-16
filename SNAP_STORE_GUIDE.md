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
