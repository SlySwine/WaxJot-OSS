# WaxJot privacy policy

December 2026 · iPhone and Apple Watch

WaxJot saves meetings on your devices. You can record and play them without an account. You choose whether OpenAI receives audio or text. WaxJot has no advertising, third-party trackers or analytics service.

## What gets recorded

Get permission from everyone present before recording or sharing. WaxJot uses the microphone when you start a recording or authorize one in advance. Scheduled standby can reserve the microphone before the start time. Practice on the Watch keeps its microphone off.

For consecutive Watch or iPhone timers, **Prepare early** can keep the microphone reserved between meetings up to an hour apart. The microphone indicator may stay visible and the device can use extra battery. Each timer writes a separate file during its scheduled interval. To avoid the extended reservation, turn off **Prepare early** and check the app before each meeting.

The paired devices exchange recording commands, schedule details, preferences, status and transfer receipts. The Watch clears its copy after verification and iPhone receipt. If a repair might leave out speech, the original stays on the Watch. Offline and damaged recordings may remain there past 30 days. The face button and iPhone backup indicator show status without the meeting title or transcript.

## How long information stays

- **Scheduled iPhone starts** can store when a matching Shortcut reached the app and when the recorder claimed that booking. These timestamps follow the booking revision. Editing, cancelling or deleting the appointment clears the old history. A quiet notification contains generic text and a scheduling identifier. It omits meeting titles, transcripts and audio.
- **Watch preparation** keeps the start, revision and consumption times of the last used wake in app preferences. The next scheduling pass discards an obsolete entry. The timestamps can suppress a duplicate wake but cannot authorize a recording or an iPhone backup.
- **Audio** expires on iPhone 30 days after recording unless you choose **Keep audio**. Cleanup may wait until WaxJot runs again. **Undo Keep** restores the original deadline. Interrupted recordings and temporary recovery files may remain while WaxJot repairs them.
- **Text** stays in your iPhone library until you delete it. This can include titles, dates, transcripts, speaker labels, summaries, tasks, personal notes and drafts. WaxJot excludes the meeting folder from device backups.
- **Status** includes booking changes, transfer and deletion identifiers to prevent duplicate work, and monthly totals for API audio usage. Deleting a meeting does not reset those totals.
- **Standby diagnostics** stay in each device’s app preferences. WaxJot keeps the latest Watch preparation times, the latest iPhone backup action time and the most recent recorder setup failure on each device. A new entry replaces the previous value for that step. A failure includes the time, setup step and a numeric system code if available. These diagnostics contain no meeting identifier, title, file path, transcript or audio. Deleting a meeting does not clear them.
- **Microphone checks** store up to three snapshots for the latest scheduled capture on each device. Each includes the time, stage, microphone permission, app mute state, whether the built-in microphone was selected and, when available, a peak level. These preferences are replaced on the next scheduled capture. The iPhone checks saved audio locally for all-zero samples. It keeps the result alongside the track, with no copy of the decoded samples saved.
- **Schedule** keeps past bookings, including ones with no recording. If you cancel, the phone can show the title while it waits for the Watch to confirm. The next iPhone app launch after confirmation or the scheduled end clears that title from the schedule. It keeps the revision and times to prevent an old start returning. An existing recording keeps its own title.

## Choose where processing happens

Review **Settings → Transcription & notes** before saving. For cloud processing, approve each meeting or authorize automatic sending for future meetings. Earlier recordings still need approval.

- **On iPhone.** Where available, choose this for both transcription and notes to process locally. Downloading language models can contact [Apple](https://www.apple.com/legal/privacy/en-ww/) or [Hugging Face](https://huggingface.co/privacy) and its delivery network. The download shares connection details such as your IP address without sending meeting content.
- **OpenAI API.** One selected track goes through your private Site or relay to OpenAI for transcription. Only connect a server you trust. It can read requests, and its host may log them. API requests can incur charges. Depending on the endpoint and account, OpenAI may keep content in monitoring logs for up to 30 days by default, with exceptions. [OpenAI API data controls](https://developers.openai.com/api/docs/guides/your-data)
- **Cloud notes and Ask.** WaxJot sends the transcript, speaker labels and any question to the chosen text service. With a private Site, you can transcribe without ChatGPT sign-in. Notes and questions use the connected ChatGPT plan. Losing plan access does not switch billing to the API. With your own relay, you can select API text processing separately. The **My notes** field stays out of these requests.
- **Shortcuts.** Approving **Draft with ChatGPT** lets your shortcut read a transcript with timestamps once within five minutes. Check the shortcut’s actions before approving. The separate **Prepare WaxJot backup** action checks a scheduled recording and does not receive a transcript.

## Accounts and control

OpenAI handles ChatGPT sign-in and receives a random ID for this installation of WaxJot. WaxJot uses account identifiers and an email address when available to recognize your account and check model access. It stores connection credentials in the iPhone Keychain. Signing in alone shares no meeting.

- **Stop automatic sending.** In **Transcription & notes**, turning off automatic processing takes effect immediately, even offline. Pending requests pause. Restarting a partial transcription may incur charges for earlier sections. Review and save to turn automatic sending back on. **Disconnect processing** removes a standard setup.
- **Private Site.** Pairing requires a Mac and a signed Debug build. The Mac can stay off afterward. If you host your own relay on a Mac instead, it must be online for processing. A paired Site replaces the standard choices. **Pause processing** stops new requests and keeps the connection. **Forget private Site** removes its credential from this iPhone. You’ll need the Mac and Debug build to pair again.
- **ChatGPT.** In **ChatGPT account**, sign out and then forget the account to remove its saved registration. You can also revoke access in ChatGPT.
- **Recording.** Review microphone and notification permissions in each device’s settings. Cancel unwanted appointments in **Schedule** and confirm that the Watch received the change.

## Delete, export and share

Open a meeting, then choose **More actions → Delete audio** to keep the written record or **Delete meeting** to remove the meeting from your library. Check for a pending copy on an offline Watch before discarding it.

**Share meeting text** lets you preview selected text, the title and date. **Back up & restore** creates a readable file that includes original and edited transcripts, private notes and saved drafts. Use **Limit by date** to narrow the export. Neither includes audio. A follow-up stays on the iPhone until you copy or share it. Protect exported copies and delete them separately.

## Privacy requests

Local deletion cannot recall material already shared. Contact the recipient or server operator for copies they hold. [OpenAI’s privacy policy](https://openai.com/policies/privacy-policy/) and [Privacy Center](https://privacy.openai.com/) explain account and deletion requests.

For WaxJot questions, contact the person who supplied your build. See the [WaxJot project on GitHub](https://github.com/SlySwine/WaxJot-OSS) for project support. Keep meeting content and credentials out of issue reports.
