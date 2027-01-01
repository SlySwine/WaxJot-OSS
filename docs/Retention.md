# What happens to recorded audio

**iPhone keeps each meeting’s audio for 30 days from the start of recording.** Open the meeting to see the deletion date and time and play the recording. If both microphones recorded, use the microphone menu to switch between them. A saved transcript, notes, edits and tasks remain available after the audio expires. A citation opens the source sentence.

- **Keep audio** saves all recordings for that meeting on this iPhone indefinitely. It also covers a Watch recording that arrives later.
- **Undo Keep** restores the original deadline. If that date has passed, WaxJot asks before deleting the audio immediately.
- **More actions → Delete audio** permanently removes the recordings early. Confirming also stops unfinished transcription. An existing transcript and notes stay, and text-only work can finish.
- **Delete meeting** removes the audio and the written meeting. Text backups never include recordings. Removing the app can erase the only copy of kept audio.
- **Library → Select** lets you remove several whole meetings at once. **Keep audio** only changes automatic expiry. It does not protect a meeting from an explicit deletion. The phone saves the selected deletion IDs before removing files. Watch removal requests wait for delivery if the other device is disconnected. An external copy you exported remains separate.

The deadline is 30 periods of 24 hours. A retry, relaunch, transcript or delayed transfer does not reset it. WaxJot checks deadlines on launch and when it becomes active, and schedules one wake for the next deadline while open. If iOS suspends WaxJot or the phone is off, cleanup can wait until the app runs again. Already deleted recordings cannot be recovered by updating the app or restoring a text backup.

## During a meeting

The microphone stays off in Practice. For a real meeting, each chosen device writes mono AAC in private app storage. A short journal allows the app to recover an interrupted recording. Recovery may create a second file alongside an incomplete original while it checks the saved portion. If repair fails before a meeting appears in the Library, its iPhone recovery notice shows the deadline. Use **Keep audio** there to preserve the original past day 30. The choice follows the recovered meeting.

Before recording, WaxJot sets [file protection until first unlock](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication) on the newly created file. On hardware, it checks the setting and stops before recording if verification fails. After the first unlock following a restart, the app can still finish and reopen the file when the device locks again. This setting cannot guarantee uninterrupted microphone access.

## Handoff and deletion

1. The Watch keeps an unconfirmed recording when the phone is away. When reachable, it first sends just the meeting and track IDs. If the meeting or its audio has already been deleted, the phone can confirm that it no longer needs the file. Otherwise the Watch sends the recording. The iPhone verifies the bytes, parses complete AAC packets, decodes the audio and saves the local index before acknowledging a new handoff.
2. After verification and receipt, the Watch queues original and repaired files for deletion. It also removes the meeting row and completed schedule from its local index. A small set of identifiers prevents replayed messages from restarting a stopped meeting. If the Watch is offline, the receipt can arrive later. Open WaxJot on both devices and choose **Retry transfer** if necessary.
3. A successful transcript releases the audio upload checkpoint. Notes and Ask use the transcript. A later Watch recording can join the meeting for playback without another transcription. On expiry or deletion the iPhone saves the list of files to remove along with the permanent deletion marker. It removes microphone tracks, recovery originals, checkpoint files and staged duplicates. Any later handoff for this meeting is acknowledged and discarded.
4. If a device loses power during cleanup, the deletion list is read again on the next launch. Bringing WaxJot to the foreground retries failed file removals and staged receipts. A failed removal in the transfer inbox keeps its manifest so the iPhone can identify the meeting after a restart.

If just the final packet is incomplete, the iPhone can save the verified playable portion as an interrupted recording. A damaged middle packet can hide intact speech. In that case the Watch keeps the original, even if an earlier release already sent a shortened copy. Retrying cannot reconstruct the missing packet. **Discard Watch copy** can permanently erase the only recording. A transfer already in progress may still reach the iPhone. To remove a delivered copy, use **Delete audio** on iPhone or delete the meeting there. The 30-day deadline applies to the iPhone. An offline Watch or a repair awaiting verification can retain audio longer.

Before moving a new Watch handoff or a repaired copy into the library, WaxJot records its file identity and destination. If saving the index fails, WaxJot rolls back the new copy. At startup, it also removes unfinished scratch copies and checks any interrupted moves against the saved index. A confirmed recording stays available until its normal deletion point. An unrelated file, an unrecognized legacy orphan or a repair whose original is unexpectedly missing is preserved when ownership or a safe rollback cannot be verified.

If the Watch has already sent a meeting, **do not remove the iPhone app to troubleshoot**. That can erase the only copy of a transcript or pending recording.

## Save or restore written meetings

In **Settings → Back up & restore**, review the number of written meetings. **Limit by date** starts with the last 30 calendar days. Change either date to include meetings that began on those days in your local time. This choice has no effect on audio expiry. For a library larger than 64 MB of exported text, save narrower date ranges as separate files.

Select **Save text backup**, review the count and choose where to save the file in Files. Anyone with that file can read private notes, drafts, speaker names and both original and corrected transcript text. Protect the file and delete any unwanted copies separately.

Use **Choose a text backup** to review the import before adding meetings. Repeated imports skip written meetings already present. If only the sound recording is on the phone, WaxJot adds the text as a separate copy. That preserves the existing recording and keeps restored text out of the transcription queue.

## Unusable results

A completed response containing only silence, punctuation or the designated `[inaudible]` markers leaves the audio available for retry until its deletion date. Retrying a completed attempt with no usable words can incur another full transcription charge. A transcript containing real words and gaps is accepted, including the gap markers. Finding some words does not prove that the model captured the entire meeting.

## Cloud processing

When approved, the iPhone selects one microphone and repackages the AAC audio in memory. Each OpenAI API request contains one original audio section. The private Site holds no audio files, meeting database or conversation history. It requests `store: false`, uses no Files API and disables implicit Astra cache writes. It can read the approved recording while forwarding it. Read the [private Site setup](OpenAI.md) before trusting a server.

OpenAI’s [API data controls](https://developers.openai.com/api/docs/guides/your-data) permit monitoring logs containing customer content for up to 30 days under default settings and longer in some cases. A successful deletion on iPhone and Watch cannot guarantee deletion by OpenAI at the same moment. An optional, separate ChatGPT plan connection can receive transcript text and questions. Its account and workspace controls also apply. A strict requirement that no provider can retain data requires leaving cloud services off.

The protected iPhone library keeps a private journal of accepted transcript sections until the final transcript replaces it. The application records a pending request before sending. If it can’t establish the outcome, it waits for a manual retry. Repeating an unfinished section can cost credits again. The [text backup](../Shared/TextBackup.swift) omits these partial sections, audio, pending requests and account authorizations. The user is responsible for any text backups they export.

## When speech recognition cannot finish

An interrupted or failed transcription can be retried before the audio expires. Choose **Keep audio** if you need more time. If you selected on-device processing, install Whisper for Bosnian or mixed speech. After an error, the meeting’s **More actions** menu offers **Transcribe again** or **Delete audio**. At deletion, WaxJot saves usable, completed OpenAI sections as an incomplete transcript if there is no final transcript. A pending reply or unpublished on-device recognition can be lost. No further requests are sent to finish that audio job.

No app can remove a file from a powered-off device immediately. WaxJot unlinks its own files. It makes no secure-erasure promise about flash storage, system services, backups made outside the app or content already shared with someone else.
