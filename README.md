# Local Edit (iOS)

An iPhone app that sends a photo and an edit prompt to **your own PC**, which
runs Qwen-Image-Edit-2511 locally. The app works only over your Wi-Fi. No
image, prompt or result goes to any cloud service.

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
| Phone uploads and edits | `~/Documents/out/genai/i` (`originals/`, `edited/`) | `localedit` only |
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
3. Pick a photo, type the edit, and tap **Edit image**. *Fast* takes about
   20 s, *Best* about 4 min. Hold the image to compare it with the original.

## Privacy guarantees and where they come from

| Guarantee | How |
|---|---|
| Wi-Fi only | `allowsCellularAccess = false`. The Edit button is disabled unless an `NWPathMonitor` sees Wi-Fi. |
| No VPN detours | Edits are blocked while a VPN tunnel is active. |
| Local addresses only | The app talks only to RFC1918 / link-local IPv4 literals (`10.*`, `172.16–31.*`, `192.168.*`, `169.254.*`). Pairing links with any other host are rejected. |
| Only your PC | TLS certificate pinned by SHA-256, plus a 256-bit token unique to this phone, obtained once with a single-use QR code. The token is stored in the Keychain as *this device only*, so it is never synced to iCloud. |
| No leftovers | Ephemeral `URLSession`: no cache, no cookies. Photos are re-encoded before upload, which strips GPS location and other metadata. |
| PC can't phone home | ComfyUI and the gateway run in the `nonet` group. The firewall allows localhost, plus replies to connections that LAN devices open. Any new outbound connection is rejected. |
| LAN-only server | The gateway binds to the Wi-Fi IP, rejects non-private client IPs, and exposes a single `/api/edit` action. ComfyUI itself stays on 127.0.0.1. ufw opens port 8443 to private ranges only. |

**Two things outside the app's control:**
- **Save to Photos:** if iCloud Photos is turned on, iOS syncs saved images
  like any other photo.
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
- `LocalImageEdit/LocalImageEditApp.swift`: app entry point; shows pairing or the editor
- `LocalImageEdit/PairingView.swift`: QR scanner (VisionKit) and paste-link pairing
- `LocalImageEdit/EditorView.swift`: photo picker, prompt, result, compare and save
- `LocalImageEdit/GatewayClient.swift`: HTTPS client with cert pinning; image re-encoding
- `LocalImageEdit/NetworkMonitor.swift`: Wi-Fi and VPN detection
- `LocalImageEdit/Pairing.swift`: pairing-link parsing; Keychain storage
