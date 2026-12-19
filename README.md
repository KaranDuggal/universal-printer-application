# Universal Printer Application

A cross-platform desktop printing app (Flutter) that talks **directly to a network
printer over IPP/IPPS** — no CUPS queue, no print server, no cloud relay.

Built first for Linux + the **EPSON L3250 Series** at `192.168.18.45`, but the
same Dart core is ready to compile for Windows, macOS, Android and iOS.

---

## Why this app exists

The system print dialog and Chrome had three problems on this printer:

| Problem | Cause | How the app fixes it |
|---|---|---|
| Pages come out in reverse order | The printer ejects face-up with `stackingorder=lastToFirst`, so pages sent 1→N stack backwards | Sends pages **N→1** (or any custom order) |
| No working black & white option | Chrome hides/mishandles the CUPS/PPD colour switch | Renders the job in **true grayscale** and sends `print-color-mode=monochrome` |
| No reverse option in Chrome | The browser dialog is too limited | Built-in **reverse**, **odd/even**, and **page range** controls |

Everything is done in-app: PDF/image → PWG raster → direct IPP. The app controls
page order, colour, media size and scaling itself.

---

## Architecture

```
 PDF / JPG / PNG
       │
       ▼
 ┌───────────────┐   ┌──────────────────┐   ┌─────────────────┐
 │  Flutter UI   │──▶│  Print pipeline  │──▶│  IPP client     │──▶ EPSON L3250
 │  Linux now    │   │  Ghostscript →   │   │  IPPS/TLS on    │    (direct,
 │  Win/Mac/     │   │  PWG raster      │   │  port 631       │     no server)
 │  Android/iOS  │   └──────────────────┘   └─────────────────┘
 └───────────────┘
```

- **No server / bridge**: the app is the only thing between the device and the printer.
- **Same Wi-Fi required**: the device and printer must be on the same LAN.
- The printer advertises IPP 1.1/2.0 and accepts `image/pwg-raster`.

### Colour rendering

Ghostscript's built-in `pwgraster` device is **monochrome-only**: it always
writes 1 bit/pixel with the "Black" colour space and ignores grey/colour options.
For **Color** jobs the app renders with `ppmraw` and encodes the pages itself as
`srgb_8` PWG Raster (`cupsColorSpace` 19, 8 bits per colour, 24 bits per pixel)
in `pwg_encoder.dart`. The printer advertises `srgb_8`, and CUPS' `pwgtopdf`
filter decodes the result back to the same colour pixels. Multi-page files follow
the PWG Raster spec: one `RaS2` sync word, then a header + bitmap per page.
**Black & White** is selected by default and uses `pwgraster` so uploads stay small.

Project layout:

```
lib/
  main.dart                     app shell + theme
  models/print_options.dart     paper sizes, colour, order logic (unit-tested)
  services/
    ipp_client.dart             minimal IPP client (TLS, attributes, jobs)
    gs_service.dart             desktop: PDF page reorder + Ghostscript → PWG + previews
    render_service.dart         picks the backend (desktop Ghostscript / Android)
    android_pdf_renderer.dart   Android MethodChannel to PdfRenderer (MainActivity.kt)
    incoming_file.dart          files received from Android "Open with" / "Share"
    launch_file.dart            file passed on the command line ("Open with" on Linux)
    pwg_encoder.dart            PWG Raster encoder: sRGB (ppm) + raw sRGB/sgray (Android)
    image_to_pdf.dart           photos → single-page PDF (self-contained writer)
    print_service.dart          end-to-end workflow
    print_history_store.dart    saved recent jobs for resuming unfinished prints
    print_keep_alive.dart       Android foreground service while printing
  models/print_job_record.dart  persisted job progress/options
  ui/home_page.dart             the whole UI
tool/
  verify.dart                   pipeline self-test (no paper)
  print_test.dart               real one-page test print
  raw_pwg_verify.dart           raw/grayscale PWG check for pwgtopdf
  install_desktop_entry.sh      registers a local Linux build for "Open with"
```

---

## Requirements

- Flutter **3.41.7** (managed by FVM — `.fvmrc` is committed)
- Ghostscript (`gs`) — its `pwgraster` device renders B&W, and `ppmraw` feeds the
  colour encoder
- poppler-utils (`pdfinfo`, `pdfseparate`, `pdfunite`, `pdftoppm`)

On Ubuntu/Debian:

```bash
sudo apt install ghostscript poppler-utils
```

Check everything:

```bash
fvm flutter doctor -v
```

---

## Run

```bash
cd myprinter
fvm flutter run -d linux
```

Build a release:

```bash
fvm flutter build linux --release
./build/linux/x64/release/bundle/myprinter
```

### Windows build (GitHub Actions)

Windows builds are produced on a `windows-latest` runner by
`.github/workflows/windows-build.yml` (no Windows PC needed to build).

1. Push the repository to GitHub (the workflow also runs on pushes to `main`).
2. Open **Actions → Windows build → Run workflow**.
3. Download the `universal-printer-windows` artifact when it finishes.
4. Extract the zip on a Windows 10/11 PC and run `myprinter.exe` from the
   `Release` folder (keep the DLLs, `data` and `tools` folders beside it).
   The workflow bundles Ghostscript (`tools\gs`) and Poppler (`tools\poppler`)
   inside the artifact, so no manual install or PATH setup is needed.

To build locally on Windows instead, install Flutter 3.41.7 and Visual Studio
2022 with the **Desktop development with C++** workload, then run
`flutter config --enable-windows-desktop`, `flutter pub get` and
`flutter build windows --release`. Local builds need Ghostscript (`gswin64c`)
and Poppler for Windows on `PATH`, or a `tools\gs` and `tools\poppler` folder
placed next to `myprinter.exe` in the same layout as the workflow artifact.
The app checks its own `tools` folder first, then `PATH`.

### Microsoft Store MSIX

The workflow also builds an unsigned MSIX package for Microsoft Store
submission:

1. Reserve the app name in **Partner Center**.
2. Open **Product management → Product identity** and copy:
   - **Package/Identity/Name** → `msix_config.identity_name`
   - **Package/Identity/Publisher** → `msix_config.publisher`
   - **Package/Properties/PublisherDisplayName** →
     `msix_config.publisher_display_name`

   Replace the placeholder values in `pubspec.yaml` with those exact values.
3. Push and run **Windows build**; download the **`universal-printer-msix`**
   artifact (`build/store/UniversalPrinter.msix`).
4. Upload that `.msix` on the **Packages** page of the Partner Center
   submission. The Store re-signs it automatically — no code-signing
   certificate is needed for Store distribution.

The MSIX version comes from the first three parts of `version:` in
`pubspec.yaml` (currently `1.0.22.0`); increase it for every Store update.
Local Store-package build: `flutter build windows --release`, bundle tools if
needed, then `dart run msix:create --store`.

### Self-tests

```bash
# Full pipeline (PDF → reverse + B&W → PWG → IPP Validate). Uses NO paper.
fvm dart run tool/verify.dart

# Colour pipeline (PDF → srgb_8 PWG → IPP Validate-Job). Uses NO paper.
fvm dart run tool/color_verify.dart [file.pdf] [dpi]

# Real one-page print (uses one sheet).
fvm dart run tool/print_test.dart

# Unit tests for page-order logic.
fvm flutter test
```

---

## Snap Store

The Snap Store name `universal-printer` is registered. To build the Linux snap
with Snapcraft installed:

```bash
snapcraft pack
```

If the LXD build container has no internet (Snapcraft fails at
`Installing build-snaps` with `HTTPError`), build through the bundled proxy
helper instead:

```bash
./tool/snap-pack-via-proxy.sh --verbose
```

It auto-detects the `lxdbr0` gateway and socket-activates LXD if needed. See
`SNAP_STORE_GUIDE.md` §8 for troubleshooting (including the `Cannot assign
requested address` proxy bind error).

After testing the generated `.snap`, upload it and release the returned revision
to the stable channel:

```bash
snapcraft upload universal-printer_1.0.22_amd64.snap
snapcraft release universal-printer <revision> stable
```

The snap bundles Ghostscript and Poppler and requests network access to connect
directly to IPP printers.

---

## Using the app

The window has two centered tabs:

- **Print** — document, page selection, printer and print settings.
- **PDF preview** — full document preview you can scroll through vertically
  before printing.

1. **Choose one or more PDFs or photos** (JPG/PNG), or drag and drop files
   onto the Print tab. A drop overlay confirms when dragged files can be
   released. Multiple files are listed under **Document**; use **Add files**
   to append more or **Change** to replace the list.
2. Open the **PDF preview** tab to check the document. With multiple files,
   the preview shows the currently active file (the same file selected in
   **Document** / **Settings**) and includes a chip selector of all uploaded
   files so you can switch between them directly. Switching files in the
   preview also updates the active file in the Print tab. Pages are stacked
   vertically — scroll down through all pages. Use the **Zoom in / Zoom out**
   controls (50%–300%, with **Reset zoom**) to enlarge a page; zoomed pages can
   be panned horizontally. Each page is rendered lazily (only when it comes
   into view) and includes a `Page N` label plus *Selected for printing* or a
   red *Not selected for printing* indicator. The preview shows the `Page N`
   stamp when page numbers are enabled.
3. Back on the **Print** tab, confirm the printer IP (default `192.168.18.45`,
   port `631`, path `/ipp/print`) and press **Test** — it should show
   *EPSON L3250 Series — idle*.
4. Pick **paper size**, **Color / Black & White**, **copies**.
5. Leave **Reverse page order** on for this printer (face-up tray).
6. Optionally set a **page range** (`1-3, 5, 8-10`) and **odds/evens**.
   With multiple files, the **Settings** card shows a chip for each file
   (and you can also tap a file in the **Document** card). Choose a file to
   edit its own full settings. Inside the Settings card below the file
   selector, the layout is two columns: the left column has **Paper size**,
   **Color**, **Copies**, **Reverse page order**, **Quality**, **Page numbers**
   and the **Pages** dropdown (with **Page range** when custom); the right
   column has the **Pages to print** section with Select all/Clear and the
   page tiles. Both columns share the same height, and the page-number grid
   fills the remaining space in its card and scrolls internally. Each file
   keeps these settings independently and the printer connection stays
   shared. On narrow phones the two Settings columns stack;
   the Print tab itself uses a single-column card layout on every screen size.

   With multiple files, turn on **Apply same settings to all files** in the
   Settings card to keep every file on one shared set of print settings.
   Turning it on copies the selected file's settings to every file and
   **replaces existing per-file page selections** using the shared page
   filter/range (each file still applies that filter to its own page count).
   While enabled, any settings change, page dropdown/range change, manual page
   tap, Select all or Clear applies to every file; newly added files inherit
   the shared settings. Turn the toggle off to return to independent per-file
   editing without changing the current settings.
7. In **Settings**, choose the file's **Pages** option on the left and use the
   **Pages to print** tiles on the right. With multiple files, selecting a file
   shows its own Pages dropdown, Page range, Select all/Clear controls and page
   tiles. Tap any page to include or exclude it (that file switches to *Custom
   page range*). This is also how you can print a one-off subset. Changing a
   file's filter or range resets only that file's ticks. The selection is per
   session.
8. Press **Print**. Multiple files are sent to the printer one after another in
   the order they appear in the Document list; each file gets its own print
   history entry.

If a job fails or the app is closed mid-print, use **Print history → Continue**
instead of re-selecting pages manually; it reloads only the remaining pages.

Use the **moon / sun** button in the header to switch between light and dark
mode. The app remembers your choice and reopens in that mode next time.

### Printing on both sides (manual duplex)

The app asks the printer which `sides` it supports over IPP
(`sides-supported`, or the older `duplex-supported` attribute) when it checks
the printer. For a single-sided printer such as the EPSON L3250/L3252 series,
a guide opens automatically at launch and a **Guide** button stays next to the
duplex status in the Printer card. The same guide is always available under
**Settings → How to print on both sides**.

1. **Even pages + Reverse order** → print, and wait for every sheet.
2. **Flip the stack** over and put it back in the input tray (don't reorder).
3. **Odd pages + Reverse order** → print. The blank sides get the odd pages.

Try a 2-page document first to confirm the flip direction. Duplex-capable
printers show *Automatic duplex: supported*; the app still sends one-sided
jobs, so the two-pass method works there too.

The **Print order** card always shows exactly which pages will be sent, in order.

**Page numbers** (Settings → *Page numbers*, off by default) stamps `Page N` at
the bottom-right of each printed page, 20 pt from the edges in 9 pt black text.
`N` is always the **original document page number**, so printing *Even pages
only* shows 2, 4, 6… and *Odd pages only* shows 1, 3, 5… — handy for collating
manual duplex jobs. The preview refreshes to show the stamp when you toggle it.
On Linux/desktop Ghostscript stamps the PDF before reordering/rendering; on
Android the built-in `PdfRenderer` draws the same label on the page bitmap.

### PDF preview tab

The preview is rendered on the device as you scroll, one page at a time, with
the same renderer used for printing (poppler/Ghostscript on desktop,
`PdfRenderer` on Android). With multiple files it follows the active file and
shows a horizontal selector for all uploaded files at the top. Pages are
stacked in a vertical scrolling list with
a page label, a *Selected for printing* / *Not selected for printing* marker, a
scrollbar, and a **Refresh** button after changing preview options. The zoom
controls scale pages from 50% to 300% in 25% steps; when zoomed wider than the
window the page list can be scrolled horizontally. Rendered pages are cached
in memory while the document is open, so scrolling back up is instant. Clicking
**Print settings** returns to the Print tab without losing any settings or
page selection.

If something fails, the red error box has a **copy** icon next to the message.
It copies the error, the current printer/settings details and the recent app
log, ready to paste into a bug report.

### "Open with" / Share integration

- **Android**: the app appears in the **Open with** chooser and the **Share**
  sheet for PDF, JPEG and PNG files. The chosen file is copied into the app
  cache and opened automatically.
- **Linux (snap, 1.0.2+)**: the desktop entry lists
  `MimeType=application/pdf;application/x-pdf;image/jpeg;image/png;` and
  `Exec=universal-printer %f`, so the app appears under *Open With* for PDFs
  and photos; the file arrives as a command-line argument and opens on launch.
  After updating, `update-desktop-database` may need a moment (or a re-login)
  before the entry shows up.
- **Linux (local build, not snap)**: register it with
  `./tool/install_desktop_entry.sh` after `fvm flutter build linux --release`.
  Remove it with
  `rm ~/.local/share/applications/com.duggal.universalprinter.desktop`.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| `HTTP 426 Upgrade Required` | The printer requires TLS; the client uses IPPS. Keep **Secure connection (IPPS/TLS)** on. |
| `... printer requires a secure (TLS) connection` | Older builds hid the real upload error behind this. The app now reports the actual cause. Large scanned jobs upload slowly (~0.4 MB/s), so the print timeout is 5 minutes — keep the app open and don't press Print twice. |
| Print takes a long time | Uploading a big raster is slow on this printer. A 52-page B&W scan is ~7 MB and takes ~20 s. Colour/600 dpi jobs are several times larger. Large jobs are automatically split into smaller sequential printer jobs (at most 8 pages / 4 MB each), so a long upload can't make the printer drop the connection near the end. On Android the PWG RLE encoding runs natively in Kotlin while each page renders, so long documents encode in seconds instead of minutes. Android runs a foreground service with CPU and Wi-Fi wake locks while printing, so turning the screen off, minimizing the app or switching apps does not interrupt the job. |
| Printer ran out of paper mid-job | The app pauses before sending the next batch and waits (up to 30 minutes) for paper to be added, the cover/jam to be cleared, or the current pages to finish. It then continues automatically — do not send the document again. |
| A print job failed or was interrupted | Look at **Print history** at the bottom of the page and press **Continue** on the failed/interrupted job. The app reloads the original file with only the remaining pages selected and all settings restored and editable, so already-sent pages are not printed twice. Up to 8 recent jobs are kept. |
| `client-error-bad-request` | Usually a malformed attribute. `print-quality` must be an IPP **enum** (handled in `ipp_client.dart`). |
| `Missing required tools` | Install Ghostscript and poppler-utils (on Windows: Ghostscript + Poppler for Windows, both on `PATH`; the app finds `gswin64c`). |
| `Could not reach printer` | Device and printer must be on the same Wi-Fi. Check the IP with `ipptool -tv ipps://<ip>:631/ipp/print get-printer-attributes.test`. |
| Prints but wrong colour | Ensure **Black & White** is selected; the job is rendered to grayscale *and* flagged `monochrome`. |
| Colour job prints black & white | Fixed: Ghostscript's `pwgraster` device is monochrome-only. Colour jobs now use `ppmraw` + the in-app `srgb_8` encoder (`pwg_encoder.dart`). B&W intentionally stays 1-bit. |

---

## Roadmap

- [x] Linux desktop MVP with direct IPPS
- [x] Reverse order, true grayscale, page range, odd/even, paper sizes, copies
- [x] Photo support (JPG/PNG → PDF)
- [x] Per-page checkbox picker (resume partially printed jobs)
- [x] Copy error + in-app logs to clipboard for easy reporting
- [x] Light / dark mode with the choice remembered between launches
- [ ] "Print test page" button in the UI
- [ ] mDNS/Bonjour printer discovery (no manual IP)
- [ ] Windows / macOS builds (reuse Ghostscript)
- [x] Android: built-in PDF renderer (`android.graphics.pdf.PdfRenderer` via a
  Kotlin method channel) + Dart PWG encoder (`sgray_8` / `srgb_8`), no external
  binaries needed. Debug APK: `fvm flutter build apk --debug`.
- [ ] iOS: same architecture needs an iOS PDF renderer (e.g. `CGPDFDocument`)
- [x] Detects automatic duplex support over IPP and shows a manual two-pass
  duplex guide for single-sided printers
- [x] Optional bottom-right page numbers (`Page N`, original document numbering)
  with preview, for collating manual duplex jobs
- [ ] Native duplex job option (`sides=two-sided-*`) where the printer supports it
- [ ] Borderless options where the printer supports them

> **Mobile note:** Android/iOS cannot send arbitrary IPP from the system dialog, but
> this app *is* the IPP client, so it can print directly. On Android the PDF is
> rendered by the platform `PdfRenderer` in `MainActivity.kt` (the page is fitted
> to the selected paper and raw pixels are streamed to disk before PWG encoding).
> iOS App Store review may require justification for direct IPP;
> sideloading/enterprise distribution always works.
