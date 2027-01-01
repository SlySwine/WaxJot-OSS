# Local Whisper on iPhone

Open WaxJot’s iPhone settings and tap **Download Whisper · 574 MB**. For a Bosnian meeting, choose **Bosanski**. Use **Automatic · Mixed** when speakers switch languages. Keep WaxJot open while it transcribes. If transcription fails, use **Transcribe again** for a fresh attempt. [Audio expires after 30 days unless you choose Keep audio](Retention.md). The transcript remains editable.

Clear pauses help. In one test with no pauses between languages, the English opening disappeared from the source transcript. Check names, dates, amounts and approvals with participants before relying on them.

The optional [multilingual Turbo Q5_0 file](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3-turbo-q5_0.bin) takes 574,041,195 bytes. Choosing Download contacts Hugging Face and its content delivery network. The app checks the pinned SHA-256 before installation and before each use. Decoding runs locally without credentials, telemetry or audio uploads. [OpenAI describes Turbo’s translation limitations](https://github.com/openai/whisper#command-line-usage).

English note generation is separate. If Apple Intelligence rejects a language in your transcript, you can still read it. With permission to send the text to OpenAI, you can also request an [optional ChatGPT draft](ChatGPT-Shortcut.md).

[whisper.cpp v1.9.6](https://github.com/ggml-org/whisper.cpp/releases/tag/v1.9.6) points to [Apple build b5907](https://github.com/ggml-org/whisper.cpp/releases/tag/b5907). [SwiftPM pins the archive checksum](../Packages/WaxJotWhisper/Package.swift). Its iOS arm64 framework binary measured 7,676,112 bytes. The app bundles the [MIT notices for the engine and weights](../Packages/WaxJotWhisper/Sources/WaxJotWhisper/Notices.txt).
