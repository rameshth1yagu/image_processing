# Local Edit (iOS)

An iPhone app that sends a photo and a prompt to **your own PC**, which runs
the AI models locally. Two tabs at the bottom:

- **Image:** edits the photo with Qwen-Image-Edit-2511.
- **Video:** turns the photo into a 5-second video with Wan 2.2 I2V A14B.
  **Extend +5 s** continues it from the last frame, up to 50 s.
- **Prompt:** turns a few words into text of the length you pick, with a
  local text model (Hermes 3 by default, or Qwen3 4B). It can also write a
  prompt for the Image or Video tab and hand it over.

The app works only over your Wi-Fi. No image, video, prompt or result goes to
any cloud service.

```
iPhone app ──Wi-Fi, HTTPS (pinned cert) + token──▶ phone_gateway.py :8443 ──localhost──▶ ComfyUI :8188 ──▶ RTX 5080
                                                    └──────── PC, firewall group "nonet": no internet ────────┘
```

The server runs on the PC as the system service `localedit`, under its own
account, and starts at boot:

| What | Where | Access |
|---|---|---|
| Code, venv, models | `/opt/localedit` | root-owned, read-only |
| Pairing token, TLS key, ComfyUI data | `/var/lib/localedit` | `localedit` only |
| Phone uploads, edits and videos | `~/Documents/out/genai/i` (`originals/`, `edited/`, `videos/`) | `localedit` only |
| ComfyUI API `127.0.0.1:8188` | firewall | `localedit` only |

Nothing running as your normal user, AI agents included, can read the images
or secrets, change the code, or call ComfyUI.

## 1. PC

The service is already installed. Useful commands:

```bash
/opt/localedit/pair.sh
```

```bash
sudo journalctl -u localedit -f
```

```bash
sudo systemctl restart localedit
```

```bash
sudo -u localedit ls ~/Documents/out/genai/i/edited
```

`pair.sh` creates a **new one-time pairing QR** each time you run it:
- **Single use:** it works for one scan, within 10 minutes. The PC deletes
  the code the moment a phone uses it.
- **Newest only:** making a new QR cancels any older one that hasn't been
  used yet.
- **Per-phone tokens:** each phone gets its own device token. The PC stores
  only a hash of it, and the token is never written to a log.

```bash
/opt/localedit/pair.sh --list
```

```bash
/opt/localedit/pair.sh --revoke-all
```

`--list` shows the paired phones. `--revoke-all` unpairs every phone.

## 2. Build and install on your iPhone (needs a Mac)

iOS apps can only be built with Xcode on macOS.

1. Clone this repo on the Mac. You need Xcode 16 or later.
2. Open `LocalImageEdit.xcodeproj`.
3. Select the **LocalImageEdit** target. Under *Signing & Capabilities*, pick
   your Team (a free Apple ID works). If Xcode says the bundle ID is taken,
   change `com.rameshthiyagu.LocalImageEdit` to something unique.
4. Plug in the iPhone and turn on Developer Mode (*Settings → Privacy &
   Security → Developer Mode*). Select the phone as the run target and
   press ▶.
5. On the phone, trust the developer profile (*Settings → General → VPN &
   Device Management*).

With a free Apple ID, the app has to be reinstalled from Xcode every 7 days.
A paid developer account removes that limit.

## 3. Pair and use

1. Open **Local Edit** and allow *Local Network* access when asked.
2. On the PC, run `/opt/localedit/pair.sh`. On the phone, tap **Scan QR
   code** (or paste the link). If pairing fails, run `pair.sh` again: each
   code works only once.
3. **Image tab:** pick a photo, type the edit, and tap **Edit image**. *Fast*
   takes about 20 s, *Best* about 4 min. Hold the image to compare it with
   the original. **Save** (ticked by
   default, in the Image and Video tabs) keeps what you typed in the hidden
   album; the same prompt typed again is not stored twice.
4. **Video tab:** pick a photo, describe the motion, and tap **Make 5-second
   video**. Then type what happens next and tap **Extend +5 s**, up to 50 s.
   Pinch the video to zoom; the speed button plays it at 0.1× to 2×.
   **Stop** (under the progress, after a confirmation) makes the PC stop the
   video it is making; nothing is kept.
   You can lock the phone or close the app; the PC keeps working and the app
   picks the video up again when you reopen it.

5. **Prompt tab:** type a few words, pick **Text**, **Image prompt** or
   **Video prompt**, a **Model** (Hermes 3 or Qwen3, remembered) and a length
   (about 30 to 1000 words), and tap **Write**. **Use for image** / **Use for
   video** puts the result in that tab's prompt box. **Copy** copies it on
   this phone only (not to your other devices). Every result is kept in the
   hidden album on the PC.
6. **Settings** (gear button in the hidden album only): the privacy screen (below), the two code words
   (**Codes**: the Notes word is kept in the phone's Keychain; changing the
   title word needs the current code and is checked and stored, hashed, on
   the PC), default Image and Video
   quality, playback speed, Save typed prompts, text model and length, and
   the PC connection (check or unpair). Stored on the phone only.

### Privacy screen (Notes)

When nobody touches or types for 3 seconds (changeable in Settings), when you
leave the app, and when it opens, a plain **Notes** screen covers the whole
app, including the album. You can type in it; Return starts a new line, and
the text stays on the phone. Tap the **Notes** title 5 times in a row: an empty note
appears. Type today's date on the phone as `MMDDYYYY` followed by the Notes
word, with no space, and the app comes back exactly where it was. Anything else typed there does nothing.
Holding a tab's title for 2 seconds, or double-tapping anywhere (except on a
title or in a text box), locks the app to the Notes screen at once. So
double-tap no longer zooms; pinch instead.
Jobs keep running on the PC and in the app while it is covered.

### Hidden album

Tap any tab's title 5 times (**Local Edit**, **Local Video** or **Local Prompt**). A password
box appears; the password is today's date on the PC as `YYYYDDMM` followed by
the title word, with no space; tap **Go**. All open
the same album: every edited photo and every video stored on the PC, newest
first, with an **All / Photos / Videos** filter.

Tap an item to view it full screen. Swipe left or right for the next or
previous item. Pinch to zoom photos and videos, and drag to
look around while zoomed. Videos have a speed button (0.1×, 0.25×, 0.5×,
1×, 1.5×, 2×); the chosen speed is remembered for every video in the app.

- **Photo:** **Edit photo** opens it in the Image tab, **Make video** opens it
  in the Video tab. You can also save it to Photos or delete it.
- **Video:** play it, **Extend +5 s** (opens it in the Video tab), save it to
  Photos or delete it.
- **Select** deletes several photos and videos at once.
- **Delete All** (at the bottom) permanently deletes every photo, video and
  prompt on the PC, after one confirmation. The photos the phone uploaded
  for them are deleted too. The PC refuses while a job is still running.
- **Prompts** lists every text written in the Prompt tab and every prompt
  saved from the Image and Video tabs (marked *Typed*), newest first. Tap
  one to expand it: the text scrolls, and **Generate**, **Copy**, **Use**
  (for image or video) and **Delete** are below it. **Generate** has the
  local text model (the one picked in the Prompt tab) write a new prompt of
  the same kind from this one; the new one appears at the top, opened.

## Text

| | |
|---|---|
| Hermes 3 (default) | Hermes 3 Llama 3.1 8B by Nous Research, Q8_0 GGUF, about 8.5 GB (Llama 3.1 licence). Run by the official llama.cpp Vulkan build (b12376) as a child process of the gateway, listening only on a private Unix socket, with `--offline` |
| Qwen3 | Qwen3-4B-Instruct-2507, bf16 safetensors (Apache 2.0), about 8 GB, run with transformers inside the gateway |
| Network | Both run in the gateway's no-network group, from local files only |
| Memory | One model at a time. Loads when a text job arrives; unloads before any image or video job, when you switch models, and after 5 idle minutes |
| Guardrails | Only what each model learned in training; Hermes 3 refuses less than Qwen3. No extra filter |
| Kept texts | Every result, and every typed prompt with Save prompt ticked, is saved for the hidden album in `texts/` next to the photos and videos (owner-only files). Prompts and results are never logged |

## Video

| | |
|---|---|
| Model | Wan 2.2 I2V A14B, Q5_K_M GGUF (high-noise and low-noise experts), umt5-xxl fp8 text encoder, Wan 2.1 VAE |
| Clip | 81 frames at 16 fps, smoothed to 32 fps with RIFE v4.26, the photo's aspect ratio, H.264 CRF 16 |
| Fast (app) | 480p, Lightx2v 4-step LoRAs (the PC's "quick" mode) |
| Best (app) | 720p, Lightx2v 4-step LoRAs (the PC's "fast" mode). The PC also has a 20-step 720p mode that the app doesn't offer yet. |
| Extend | Starts from the exact last frame (saved losslessly), joined without a duplicate frame. Each 5 s clip is kept as made, and the joined video is encoded fresh from those clips, so extending doesn't re-compress the start again and again. Quality still drifts slowly with each part (the model only sees the last frame); the limit is 10 parts (50 s). |

Image and video jobs share the GPU and run one at a time. Each video runs in two passes
(high-noise expert, then low-noise expert) with ComfyUI's models unloaded
before, between and after, because the models don't fit in 30 GB of RAM
together.

Install or update the video feature (moves the verified models into
`/opt/localedit` and restarts the service):

```bash
sudo ~/Documents/local/genai/image/install_video/install.sh
```

## Privacy guarantees and where they come from

| Guarantee | How |
|---|---|
| Wi-Fi only | `allowsCellularAccess = false`. The Edit button is disabled unless an `NWPathMonitor` sees Wi-Fi. |
| No VPN detours | Edits are blocked while a VPN tunnel is active. |
| Local addresses only | The app talks only to RFC1918 / link-local IPv4 literals (`10.*`, `172.16–31.*`, `192.168.*`, `169.254.*`). Pairing links with any other host are rejected. |
| Only your PC | TLS certificate pinned by SHA-256, plus a 256-bit token unique to this phone, obtained once with a single-use QR code. The token is stored in the Keychain as *this device only*, so it is never synced to iCloud. |
| No leftovers | Ephemeral `URLSession`: no cache, no cookies. Photos are re-encoded before upload, which strips GPS location and other metadata. |
| PC can't phone home | ComfyUI and the gateway run in the `nonet` group. The firewall allows localhost, plus replies to connections that LAN devices open. Any new outbound connection is rejected. |
| LAN-only server | The gateway binds to the Wi-Fi IP and rejects non-private client IPs. It exposes only image-edit and video jobs, plus the password-locked albums. ComfyUI itself stays on 127.0.0.1. ufw opens port 8443 to private ranges only. |
| Albums need the password | Viewing, deleting or extending anything stored on the PC needs a short-lived key from the date password. A job's own result is available only to the phone that made it. |

**Two things outside the app's control:**
- **Save to Photos:** if iCloud Photos is turned on, iOS syncs saved images
  and videos like any other.
- **Picking photos stored in iCloud:** iOS may download the original from
  iCloud. That is Apple downloading your own photo to the phone; nothing is
  uploaded.

## If the PC's IP changes

The certificate doesn't change, but the address does. Restart the service
(`sudo systemctl restart localedit`), then in the app tap ••• → *Unpair this
PC* and scan a fresh QR from `/opt/localedit/pair.sh`. Better: give the PC a
fixed DHCP reservation in your router.

## Files

- `LocalImageEdit.xcodeproj`: Xcode 16 project (iOS 17+). It uses a synced
  folder, so files added to `LocalImageEdit/` are picked up automatically.
- `LocalImageEdit/LocalImageEditApp.swift`: app entry point; shows pairing or the tabs
- `LocalImageEdit/MainView.swift`: bottom tabs, opens the hidden album and routes picks to a tab, connection bar, looping video player
- `LocalImageEdit/PairingView.swift`: QR scanner (VisionKit) and paste-link pairing
- `LocalImageEdit/EditorView.swift`: Image tab: photo picker, prompt, result, compare and save
- `LocalImageEdit/VideoView.swift`: Video tab: photo to video, Extend +5 s, play and save
- `LocalImageEdit/GalleryView.swift`: password box and the hidden album grid (photos and videos)
- `LocalImageEdit/AlbumVideo.swift`: video tiles in the album
- `LocalImageEdit/AlbumViewer.swift`: full-screen album viewer: swipe between items, zoom, actions
- `LocalImageEdit/GatewayClient.swift`: HTTPS client with cert pinning; image re-encoding
- `LocalImageEdit/NetworkMonitor.swift`: Wi-Fi and VPN detection
- `LocalImageEdit/Pairing.swift`: pairing-link parsing; Keychain storage
- `LocalImageEdit/PrivacyCover.swift`: the Notes privacy screen (idle, background and launch)
- `LocalImageEdit/SettingsView.swift`: Settings (opened from the album)
