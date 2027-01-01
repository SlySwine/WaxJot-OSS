# Start here with WaxJot

**First goal** — record ten seconds on your Apple Watch and play it back from the Library on your iPhone. You can do that without a cloud account, API key or subscription.

WaxJot can record on either device. Your Watch can record away from your phone and transfers the file when it reconnects. It clears its copy after the iPhone confirms receipt. On the phone, audio expires after 30 days unless you choose **Keep audio**. Transcripts, notes and edits stay until you delete them.

## Before you download

- A Mac with Xcode 27, iOS and watchOS platform support, and an internet connection for the first build.
- An iPhone with iOS 26 or later and a paired Apple Watch with watchOS 26 or later. Use an Xcode version that supports both installed OS versions.
- An Apple developer team that can register [App Groups](https://developer.apple.com/help/account/identifiers/register-an-app-group/). The Watch and its face button share one. If your team lacks that capability, try the iPhone simulator first.

## 1. Download the project

[Download the v0.1.1 source ZIP](https://github.com/SlySwine/WaxJot-OSS/archive/refs/tags/v0.1.1.zip) or choose **Code → Download ZIP** on the project page for the latest source. Unzip the download and open the extracted folder. A Mac and Xcode are required to build and sign your own copy.

**Just looking?** Open `WaxJot.xcodeproj`, choose the **WaxJot** scheme and an iPhone simulator, then press **⌘R**. Choose **Explore a sample meeting**. The sample lets you try search, timestamps and notes without recording. Real Watch transfer needs the paired devices.

## 2. Sign your own copy

1. Add your Apple Account in **Xcode → Settings → Accounts**. Find your team ID in your [Apple developer account](https://developer.apple.com/account/). Use the team ID, never a password.
2. In the downloaded project's `Config` folder, create a plain-text file named `Local.xcconfig`. Make sure its name doesn't end in `.txt`. Paste these two lines and replace **both** example values.

   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   WAXJOT_ID = com.example.yourname.waxjot
   ```

3. Use an identifier unique to you. Xcode uses it to name the companion app, extensions and shared group. Keep it and the signing team the same for future updates to preserve your library. Git ignores this local file.
4. Open `WaxJot.xcodeproj`. Let Xcode finish downloading the pinned audio library. Leave **Automatically manage signing** on. If Xcode needs your team, select the same team in **Signing & Capabilities** for the iPhone app, Watch app, watch-face extension and backup extension.

## 3. Run it on your hardware

1. Plug the unlocked iPhone into the Mac, accept **Trust** if asked and keep the unlocked Watch nearby. Leave Wi-Fi and Bluetooth on. Open [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub/) in Xcode and follow the pairing prompts for both devices.
2. On **each device**, open **Settings → Privacy & Security → Developer Mode**. Turn it on, restart and confirm when asked. If the switch is missing, start pairing with Xcode first. [Apple's Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
3. Choose **WaxJot** in Xcode's scheme menu and your **iPhone** as the destination. Press **⌘R**. Wait for the Library to open.
4. Choose **WaxJot Watch** and your **Apple Watch** as the destination. Press **⌘R**. Wait for **Practice · Mic off** on the Watch. You can disconnect the cable after installation.

## 4. Practice with the mic off

Leave **Practice** on. Tap **Try recording**, check that the timer advances, then tap **Stop**. Practice creates no audio file.

For the face button, press and hold a **Modular** face, tap **Edit**, swipe to complications, tap a circular slot and choose **WaxJot**. Tap the waveform to start practice. Return to the face and tap the stop square to end it. The face can briefly open the Watch app. The white Watch app icon stays the same when you change your accent.

## 5. Make one short recording

1. Get permission from everyone taking part. On the Watch, turn off **Practice**. When WaxJot asks **Enable recording?**, tap **Enable**. Allow microphone access if watchOS asks.
2. Tap **Record**. Wait for **Recording** and the timer. Say a test sentence, wait ten seconds, then tap **Stop**.
3. Open **Library** on your iPhone, tap the new meeting and play it back. If the Watch says **Waiting for iPhone**, keep both devices nearby and use **Retry transfer** if shown. Leave the Watch copy in place until transfer finishes.

## Choose how to make notes

### Use your iPhone without a cloud account

1. Tap the gear in the Library, then **Transcription & notes**.
2. Set **Transcription** to **On iPhone** first. That makes **On iPhone** available under **Notes & Ask**. Select it there too.
3. Tap **Use on-device processing**, then **Save settings**. Return to Settings and choose **Language**.
4. For **Bosanski** or **Automatic · Mixed**, tap **Download Whisper · 574 MB**, then **Download 574 MB**. Keep the app open until the download finishes. [About local Whisper](Whisper.md)
5. Open the meeting to transcribe it if prompted. Local notes and questions need a compatible iPhone with Apple Intelligence enabled and its model ready. Recording and playback work independently.

### Optional cloud setup

Follow the [setup and billing guide](OpenAI.md). A private server handles paid audio transcription. Connecting ChatGPT for text does not supply API credits. The source download contains no shared access to anyone else's account. Keep all keys and passwords out of the project.

## Try a scheduled recording

1. On the Watch, enable reminders. With the phone locked, tap **Test alert**, return to the clock and wait 40 seconds. If you only find it in Notification Center, check your Watch notification settings and Focus before relying on reminders.
2. Schedule a short Watch meeting on the phone. Give yourself time to check that the Watch received it. Keep **Practice** off for real audio.
3. Tap **Get ready** on the Watch reminder and wait for **Ready**. If the alert is quiet, check Notification Center or open WaxJot on the Watch. A saved appointment alone cannot guarantee microphone access.
4. At the start, check for **Recording** and a running timer. After the end, check the iPhone Library for the playable file. If the phone has no file, check the Watch transfer queue before deleting anything.

Allow for a tap before the meeting. Automatic first starts from idle and iPhone backup are experimental. Test your own devices before using this for anything important.

**Protect your work** — In Library, search for a speaker or phrase to go straight to the matching transcript. Use **Settings → Back up & restore** to save your written meetings, including personal notes and original wording. Use **Limit by date** for a smaller file. The file is readable and contains no audio. See [privacy and retention](Privacy.md) before sharing it.

If setup fails, check **Signing & Capabilities** first. A duplicate identifier needs a unique `WAXJOT_ID`. A missing App Group requires a team with access to that capability. A device missing from the destination menu needs pairing, an unlock or the matching platform installed in Xcode. Avoid deleting the app when troubleshooting an existing library.
