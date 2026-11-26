# CameraShots

Point your phone at your monitor, take the picture, and get a screenshot of the area in view instead of a photo of a screen.

While the phone page is open, a Windows tray or macOS menu bar app shows small markers on your monitors. The phone uses them to work out where it is pointing, and the computer takes the actual screenshot. The markers are hidden from its screenshots. The shot appears on your phone and, by default, on the computer clipboard.

The app runs a small web server on your computer. I use [Tailscale Serve](https://tailscale.com/kb/1312/serve) to give it an HTTPS address that only devices on a Tailscale network can reach. The phone needs Tailscale as well.

## Requirements

- Windows 10 version 2004 or newer, or macOS 14 or newer
- [Odin](https://odin-lang.org/docs/install/), plus the Microsoft C++ Build Tools on Windows or the Xcode Command Line Tools (`xcode-select --install`) on macOS
- [Tailscale](https://tailscale.com/download) on the computer and phone, signed in to the same network
- A phone with a camera and a modern browser

## Setup

1. Start Tailscale Serve:

   ```sh
   tailscale serve --bg 47810
   tailscale serve status
   ```

   If asked, follow the link to turn on HTTPS. Note the `https://...ts.net` address. On macOS, if `tailscale` is not found, use `/Applications/Tailscale.app/Contents/MacOS/Tailscale`.

2. Build the app and give it that address, without a path.

   Windows:

   ```powershell
   .\build.bat
   .\camerashots.exe --url https://YOUR-PC.YOUR-TAILNET.ts.net
   ```

   macOS:

   ```sh
   ./build.sh
   open CameraShots.app --args --url https://YOUR-MAC.YOUR-TAILNET.ts.net
   ```

   Allow **Screen & System Audio Recording** when macOS asks, then quit and reopen the app. Use `open`, as above, so that the permission goes to CameraShots and not to your terminal.

   The address is saved, so next time just run `.\camerashots.exe` or open `CameraShots.app`. A pairing page opens in your browser.

3. Connect Tailscale on your phone, scan the QR code and allow camera access.

You can pair several phones by scanning the same code.

### Add to the Home Screen

- **iPhone:** open the page in Safari, tap **Share**, then **Add to Home Screen**.
- **Android:** in Chrome, open the menu and choose **Add to Home screen** or **Install app**.

## Use

Point the phone at a monitor. When the yellow border appears, take the pic. The computer shows a notification for each capture.

Click the tray or menu bar icon for:

- **Pair phone...** shows the QR code.
- **Reset pairing** creates a new token, which unpairs all phones. Scan the new code.
- **Copy shots to clipboard** turns clipboard copying on or off until you quit.
- **Quit** stops the app.

## Security

- **The QR code is a password.** Anyone with it who can reach your computer over Tailscale can capture any part of your screen while the app is running. It does not expire. If it leaks, use **Reset pairing**.
- Each phone shares the same token, so you cannot revoke just one.
- Camera frames are processed on the phone and are not uploaded.
- The token is stored unencrypted in `%LOCALAPPDATA%\CameraShots` (Windows) or `~/Library/Application Support/CameraShots` (macOS), in both `token` and `pair.html`.
- Capture notifications can be hidden by Do Not Disturb. On macOS the menu bar icon also changes for a few seconds.
- On macOS, screenshots and recordings made by other apps may include the markers while they are showing.

## Troubleshooting

| Message | Fix |
|---|---|
| Not paired. Scan the QR code from the CameraShots menu. | Scan the current code. |
| CameraShots is not running on the computer. | Start the app, then check that `tailscale serve status` points to port 47810. |
| Cannot reach the computer. | Check that Tailscale is connected on both devices and the computer is awake. |
| Could not listen on 127.0.0.1:47810 | Another program is using the port. |
| display layout changed, try again | Point at the monitor again. |
| Allow Screen Recording on the Mac, then quit and reopen CameraShots. | Allow CameraShots in **System Settings > Privacy & Security > Screen & System Audio Recording**, then reopen the app. If it is already on, remove it from the list and add it again: rebuilding resets the permission. |
| Camera unavailable | Allow camera access for the site in your phone's browser. |

To change the address, quit the app and run it again with `--url`.

To stop sharing the app, run `tailscale serve --https=443 off`.

## Development

Files in `web/` are embedded when you build, so rebuild and restart after changing them.

To test in a browser on the computer, quit the app and run it with `--url http://127.0.0.1:47810`. This replaces the saved address.

To use another port, add `-define:PORT=12345` to the command in `build.bat` (or run `./build.sh -define:PORT=12345`) and give Tailscale Serve the same port.

To keep the macOS permission between builds, set `CODESIGN_IDENTITY` to a signing certificate when you run `build.sh`.

- `src/`: app and web server. `*_windows.odin` is Windows only; `*_darwin.odin` and `macos.m` are macOS only
- `web/`: phone page and pairing page

`web/aruco.js`, `web/cv.js` and `web/qrcode.js` are third-party code. See their headers for licenses.
