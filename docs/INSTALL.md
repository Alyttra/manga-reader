# Install Mio Manga

Mio Manga is a free manga reader. It isn't on the App Store, so the steps below install it directly. Follow the section for your device, top to bottom. Nothing else to read.

---

# iPad or iPhone

You need: a Windows PC or Mac for the first install only, a USB cable, Wi-Fi, and an Apple ID (a free one is fine, nothing is charged). Takes about 20 minutes.

## Part 1: On your iPad/iPhone

1. Open the **App Store**, search **LocalDevVPN**, and install it.
2. Open LocalDevVPN and tap **Connect**. Tap **Allow** if it asks to add a VPN, then enter your passcode. (This is not a real VPN. It's how SideStore talks to your own device. Turn it on whenever you install or refresh apps.)

## Part 2: On your computer

3. **Windows only:** install iTunes from apple.com/itunes (the direct download from Apple, or the Microsoft Store version). You don't need to use it. Mac users skip this.
4. Download **iloader** from https://github.com/nab138/iloader/releases : the `.dmg` for Mac, or the `.msi` for Windows. Install and open it.
5. Plug your iPad/iPhone into the computer with the cable. If it asks **Trust This Computer**, tap **Trust** and enter your passcode.
6. In iloader, sign in with your Apple ID (watch the capitals, it's case-sensitive), pick your device, and choose **Install SideStore (Stable)**. Wait until it finishes.

## Part 3: Back on your iPad/iPhone

7. Open **Settings › General › VPN & Device Management**. Under **Developer App**, tap your Apple ID, then **Allow & Restart** (enter your passcode if asked).
8. Open **Settings › Privacy & Security**, scroll to the bottom, turn on **Developer Mode**, and let the device restart.
9. Open **LocalDevVPN** and tap **Connect**.
10. Open **SideStore** and sign in with the same Apple ID you used in iloader.
11. Tap **My Apps**, then tap the **7 DAYS** badge next to SideStore to refresh it. If it asks to revoke or create a new certificate, tap **Yes** / **Refresh Now**.

You can unplug now. The computer isn't needed again.

## Part 4: Add and install Mio Manga

12. In SideStore, tap **Sources**, then **+**, paste this link, and tap **Add**:
    ```
    https://github.com/Alyttra/manga-reader/releases/latest/download/apps.json
    ```
13. Open the **Mio Manga** source and tap **Free** next to Mio Manga. Wait for it to finish. (Keep LocalDevVPN connected.)
14. Mio Manga is now on your home screen.

## Updates and the 7-day refresh

- Apps installed this way stop opening after **7 days** unless they are refreshed. SideStore does it for you, but only if LocalDevVPN is connected and Wi-Fi is on.
- Easy habit: once or twice a week, connect LocalDevVPN, open SideStore, go to **My Apps**, and tap **Refresh All**. Your library and settings are kept.
- If Mio Manga won't open, it just expired. Do the same thing: LocalDevVPN **Connect**, then SideStore › My Apps › **Refresh All**.
- New versions of Mio Manga appear in SideStore › My Apps with an **Update** button.

---

# Android

1. On your phone, open https://github.com/ImranR98/Obtainium/releases/latest and download the Obtainium `.apk` (pick `app-arm64-v8a-release.apk` if unsure). Open it and tap **Install**. Allow "install from this source" if Android asks.
2. Open **Obtainium**, tap **Add App**, paste this, and tap **Add**:
   ```
   https://github.com/Alyttra/manga-reader
   ```
   Leave all other options as they are.
3. Tap **Install**.
4. Obtainium checks for new versions on its own. When it says an update is ready, tap **Update**.

---

# Send feedback

Found a bug or have an idea? In Mio Manga, open **Settings › Send feedback**, choose Bug or Idea, and type what happened. Your app version and device are added automatically.

---

# After you install

See the [user guide](USER_GUIDE.md) for a quick tour of what Mio Manga can do.
