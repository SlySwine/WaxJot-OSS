# WaxJot

**v0.1.0 Developer Preview · Build 49**

Record a conversation on Apple Watch or iPhone, then review the audio, transcript and notes in the iPhone Library. Build and sign your own copy in Xcode.

[Download the source ZIP](https://github.com/SlySwine/WaxJot-OSS/archive/refs/tags/v0.1.0.zip) · [Installation guide](docs/StartHere.md) · [Privacy](docs/Privacy.md)

## Build a private copy

[Start here](docs/StartHere.md) for installation, signing, microphone permissions and a ten-second recording. You need a Mac with Xcode, a compatible iPhone and paired Watch, and your own Apple development team with App Groups. The Xcode project downloads a pinned audio dependency.

**On the Watch face**, use the waveform to start and the square to stop. Practice mode lets you try the controls with the microphone off.

**For scheduled recordings**, plan to tap **Get ready** on the Watch reminder and wait for **Ready**. Check the running timer at the start. Reminders can be quiet. Fully unattended first starts and phone backup remain experimental.

## Your recordings

Ask everyone before recording. The Watch transfers audio to the paired phone and clears its copy after confirmation. iPhone audio normally expires after 30 days unless you choose **Keep audio**. See [retention and exceptions](docs/Retention.md) and [privacy](docs/Privacy.md).

Recording and playback work without a cloud account. For local processing choose **On iPhone** for both settings. See [local Whisper](docs/Whisper.md) for the optional language model download.

For cloud features, configure [your own accounts and private service](docs/OpenAI.md). Cloud transcription can incur API charges. Keep the relay private and use its server-side secret storage for provider credentials. Never include keys, passwords, pairing codes, recordings or transcripts in source control, screenshots, issues or pull requests.

## Development

Run `swift test` from the project root for the shared rules. These tests do not exercise physical microphones or Watch notification delivery. The [optional relay](Relay/README.md) has separate offline tests.

## License

WaxJot is licensed under the [Apache License, Version 2.0](LICENSE). The Whisper engine and model retain their own [MIT notices](Packages/WaxJotWhisper/Sources/WaxJotWhisper/Notices.txt).
