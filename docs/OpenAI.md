# Choosing models and billing in WaxJot

A paired iPhone uses two separate permissions. A private ChatGPT Site can authenticate the iPhone to an OpenAI API project for audio. A ChatGPT login can grant the iPhone permission to request English notes and ask questions about transcript text. Neither permission starts the microphone.

| What runs | Input | Account and reasoning |
| --- | --- | --- |
| Transcription | The original recording from the chosen microphone, one short M4A section at a time | The private Site’s API project. Choose GPT-6.3 Astra (Low by default) or GPT-Transcribe |
| Meeting notes | Transcript lines with speaker labels where present | Your ChatGPT account’s model and effort (previously approved setups retain Astra Medium) |
| Ask | One question and the meeting transcript | The same ChatGPT plan, model and reasoning as notes |
| Capture and transfer | Microphone audio from iPhone, Watch or both | The devices handle this locally |

[OpenAI supports original audio with Astra](https://developers.openai.com/api/docs/guides/audio-understanding) and [documents the separate limits on ChatGPT plan access](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations). The settings below let you compare results. The offline tests do not measure live model speed or accuracy.

## Connect once

1. Use the same OpenAI account email on ChatGPT and the API platform. For eligible Pro accounts, go to **ChatGPT → Settings → Billing → API credits**. Review the receiving organization before claiming. Check **Billing → Credit grants** in that organization. An eligible subscription alone does not prove a grant is active. [Credit eligibility and activation](https://developers.openai.com/api/docs/guides/chatgpt-api-credits).
2. Configure the [owner-private Site](../Relay/README.md) with its own restricted project key. Keep the server secret on the Site. The [development pairing helper](PrivatePairing.md) connects the paired iPhone to that Site using a separate service credential. This leaves recording and uploads off. Keep the Site owner-only.
3. In the iPhone app, open **Settings → ChatGPT account → Continue with ChatGPT**. OpenAI handles the password and any verification. Review the account and grant plan access if you want ChatGPT to write notes. No meeting content is sent during sign-in. [Connection and revocation details](ChatGPTSignIn.md).
4. Open **Transcription & notes**. Review your private Site address. **Check connection** checks the Site’s configuration without sending meeting data or contacting a model. A successful check cannot confirm project balance or model access.
5. Choose whether to approve each meeting or **Process new meetings automatically**. Review and save. If there is no linked plan, the audio-only choice creates transcripts and defers notes. Sign in and review your settings again to allow text processing.
6. Record only with permission. After transfer, if automatic processing is off, open the meeting. Choose **Transcribe Watch audio**, **Transcribe iPhone audio** or **Transcribe automatically** as available. Review the microphone and destination before confirming. Existing meetings require separate approval. The app shows which service will receive data.

## Compare two settings

In **Settings → Transcription & notes**, change the two sections independently. Review the confirmation before saving. Existing approvals never give an unavailable model permission to switch itself to another one.

- **Transcription · OpenAI API** offers [GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra) with Low, Medium, High, Extra high or Max reasoning. [GPT-Transcribe](https://developers.openai.com/api/docs/guides/speech-to-text) has no reasoning selection. It returns text with a timestamp at the start of each short section. The audio estimate follows the chosen model.
- **Notes & Ask · ChatGPT** lists the models and reasoning levels your account offers. A model with no adjustable levels uses its own default. The same selection serves both notes and follow-up questions. If access needs checking, open **ChatGPT account → Check ChatGPT access**. Choose again if a saved option is no longer offered.
- To retry a failed summary, open the saved meeting and tap **Generate notes**. That sends transcript text only. **Transcribe again** sends audio and may charge the API project again. Review the warning about replacing any edits first. To test different text settings without repeating transcription, ask the same question after changing the text selection.

## During use

An approved request can finish while you lock the phone if iOS allows it. Between sections, WaxJot saves its place and requests processing time for eligible cloud work. iOS decides when to grant that time. Open WaxJot to resume sooner. If the last request might have reached OpenAI, WaxJot waits for your confirmation before repeating that section. A background wake never starts a microphone or signs you into ChatGPT. On-device speech recognition requires the foreground.

A transfer can finish after a meeting ends. An unconfirmed Watch copy stays on the Watch until receipt. With two recordings, the iPhone compares available sources before sending one. Once an upload begins, another microphone cannot trigger a second bill automatically. The app does not splice the two recordings together.

Astra preserves the original speech language and estimates times and voices within each part. Voice numbers restart in each part. Speaker identity and deadlines can be wrong. Tap a citation to check the text. Notes and questions exclude audio, earlier transcript versions, the meeting title and the private **My notes** field.

The phone keeps all tracks for 30 days from recording. **Keep audio** extends retention until you remove the audio or restore the original deadline. **More actions → Delete audio** keeps the transcript and notes. The Watch removes its copy on confirmed delivery. See [retention and exceptions](Retention.md).

## If a long meeting stops processing

The private service [allows 120 Astra sections or 480 GPT-Transcribe sections per running instance](../Relay/README.md#limits-and-privacy) in a 24-hour window starting with its first audio request. Astra sections cover up to four minutes each. GPT-Transcribe uses roughly one minute per section. A continuous eight-hour recording can need a 121st Astra section or a 481st GPT-Transcribe section because the encoder adds a few samples. Shorter meetings, retries and earlier requests can also use up the allowance. This limit affects transcription. Watch recording time depends on battery and storage.

If WaxJot reports the daily limit, leave the meeting on the iPhone. After the window resets, open **More actions → Transcribe again**. Keep the same settings and microphone so WaxJot can resume from the last saved section. Look for **Resume** in the confirmation. If it says **Start over**, cancel and check the microphone choice first. Starting over can incur additional charges. Select **Keep audio** before the deletion date if you need more time.

The [offline test](../Relay/handler.test.mjs) confirmed both routes rejected the extra section before reaching the simulated provider and accepted an explicit retry after the window reset. Server restarts and multiple instances can change the effective allowance. This counter cannot guarantee a spending cap.

## Control automatic sending

In **Transcription & notes** on a paired iPhone, enable **Process new meetings automatically**, then **Limit automatic audio** to select a number of hours. This optional control checks the remaining recording before each request. If it would exceed the time allowance, manual approval is required. The same 30-day rule applies while a recording waits for approval. Manual requests and retries count toward the same total. Explicit approval can exceed the allowance.

The API audio meter shows attempted time since tracking began on this iPhone and the number of audio sections that included a usage report. The count includes requests interrupted before a reply, even if they never reached the provider. Usage reports contain token counts from [completed responses](https://developers.openai.com/api/reference/resources/responses/streaming-events). A missing report leaves the cost unknown. GPT-Transcribe adds attempted time without Astra token counts. Only aggregate counters for the current UTC calendar month are kept. Deleting a meeting does not erase these counters. Neither a text backup nor a Watch transfer includes them.

The time allowance does not enforce a dollar cap or synchronize with other devices, subscription renewal dates, provider grants or other API activity. Check [API usage](https://platform.openai.com/settings/organization/usage) and [credit grants](https://platform.openai.com/settings/organization/billing/credit-grants) for actual billing.

## Costs and privacy

- The in-app calculator compares forecast usage with $100. For one recording, [Astra audio](https://developers.openai.com/api/docs/guides/audio-understanding) counts 1,200 billable input tokens per minute. At [standard rates](https://developers.openai.com/api/docs/pricing) of $8 per million input and $40 per million output tokens, audio input alone is $0.576 per hour. An example hour with 3,000 prompt tokens and 16,000 transcript output tokens totals about $1.24 before extra reasoning, retries and any other adjustments. That is about 80 hours for $100. The estimate cannot check your balance or enforce a spending limit.
- Eligible API grants can be prorated, expire and be followed by paid credits. Check the receiving organization’s [billing settings](https://platform.openai.com/settings/organization/billing/overview). A dedicated [hard limit on a project key](https://help.openai.com/en/articles/9186755-managing-your-work-in-the-api-platform-with-projects) can help control spending where available. It resets by calendar month, which may differ from your subscription cycle. Enforcement can lag.
- ChatGPT plan usage and workspace limits apply separately. Losing that access cannot move requests to the Site’s API key. Use **Generate notes** after restoring access.
- The private Site forwards the approved recording in memory. OpenAI can retain content under its [API monitoring policy](https://developers.openai.com/api/docs/guides/your-data), even with response storage disabled. Fully local handling is available only with cloud features disabled.
