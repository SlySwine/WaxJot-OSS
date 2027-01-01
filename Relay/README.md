# Private WaxJot relay

The relay keeps an OpenAI project key on a server you control. A paired iPhone can send one audio section at a time. The Watch never contacts the relay. For local notes, skip this setup and choose **On iPhone** for both **Transcription** and **Notes & Ask**.

| Connection | Audio | Notes and Ask |
| --- | --- | --- |
| Owner-private ChatGPT Site | GPT-6.3 Astra with selectable reasoning or GPT-Transcribe, billed to the Site’s API project | Direct text requests to the selected ChatGPT account with account-specific model and reasoning options |
| Private Node server with `WAXJOT_ASTRA_ONLY=1` | GPT-6.3 Astra audio with Low reasoning | Choose **ChatGPT plan** on the phone |
| Private Node server in general mode | GPT-Transcribe by default, GPT-6.3 Astra with explicit opt-in | Choose **ChatGPT plan** or **OpenAI API**. API text requests use the relay’s project and may incur charges. |

**Get permission before sharing meeting audio or text.** The relay operator can read anything you send through it. ChatGPT plan access and API billing are separate. Audio sent to Astra requires API access even when you are signed in to ChatGPT. [OpenAI’s plan access limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations) explain why phone-to-ChatGPT requests use text only.

## Owner-private ChatGPT Site

This route uses `site.mjs`, `status.mjs`, `handler.mjs` and `events.mjs`. Keep the Site restricted to **only its owner**. The adapter relies on the hosting service to authenticate every visit and service request before entering this code. Making it public would remove this protection.

To assemble the worker locally with Node.js 22 or later, run `node scripts/prepare-private-site.mjs` from the project root. This writes `.build/PrivateWaxJotSite/worker/index.js`. It does not deploy a Site or configure credentials. Use only an owner-private deployment that enforces the access checks described above.

1. Configure `OPENAI_API_KEY` through the supported server-side Site secret flow. Keep the value out of source, deployment manifests, browser code and the iPhone. Enable only the needed endpoints for the key, Responses for Astra and Audio Transcriptions for GPT-Transcribe.
2. Pair the iPhone with that exact Site’s HTTPS origin and service credential. The app validates the two-label host under `chatgpt.site`. It sends the credential only in `OAI-Sites-Authorization` to that origin. The hosting service consumes it. Use only the owner’s own Site.
3. The phone checks `GET /v1/waxjot` with the header `WaxJot-Audio-Options: 1`. Version 1 replies include `audioOnly: true`, `astraOnly: false` and allowlists for `audioModels` and `reasoningEfforts`. The legacy `astraAudio` flag indicates key configuration. Without this header older builds receive the original Astra-only handshake. A newer phone talking to an older Site permits only Astra Low. The check sends no recording and makes no model request. It cannot establish the balance, model access or key validity.

The only paid operation on this Site is transcription. For Astra, the relay validates the instruction, part number and reasoning choice, then rebuilds the prompt from the M4A duration. GPT-Transcribe receives the same selected source in shorter sections without an effort parameter. The Site refuses arbitrary prompts, text-only requests and caller-selected endpoints. Notes and questions travel directly to the selected ChatGPT account. A failed request never changes the billing route.

## Self-host on a Mac

Use Node.js 22 or later. The server uses built-in modules and starts only when explicitly enabled. Keep the Mac awake and reachable while processing.

### 1. Protect the API project

Create a dedicated, restricted [project API key](https://platform.openai.com/api-keys). Grant write access only to the endpoints you enable. Astra uses `/v1/responses`. GPT-Transcribe uses `/v1/audio/transcriptions`. Set a [hard spend limit](https://developers.openai.com/api/docs/guides/spend-limits) on that key. Alerts alone allow requests to continue. Enforcement can lag slightly.

### 2. Create the private files

Run this once in macOS zsh. It asks for the key without showing it and writes a separate 32-byte random pairing secret. Both files stay in `~/.config/waxjot`, outside the checkout. The commands refuse to overwrite an existing setup.

```zsh
(
  set -eC
  set +x
  umask 077
  mkdir -p "$HOME/.config/waxjot"
  chmod 700 "$HOME/.config/waxjot"
  cd "$HOME/.config/waxjot"
  read -rs 'project_key?Paste your restricted project key and press Return  '
  printf '\n'
  printf '%s\n' "$project_key" > project.key
  unset project_key
  node -e 'const fs = require("node:fs")
    const code = "wj_" + require("node:crypto").randomBytes(32).toString("base64url")
    fs.writeFileSync("pairing.token", code, { mode: 0o600, flag: "wx" })'
)
```

Treat the pairing code like a password. Use a private password manager to transfer it to your phone. Keep credentials out of command arguments, screenshots, tickets and Git. If it is exposed, stop the server, replace the pairing code and pair again. Revoke any exposed project key at OpenAI. [OpenAI’s key safety guidance](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety) covers storage and rotation.

### 3. Choose a private network and trusted certificate

Place the PEM certificate chain in `cert.pem` and matching private key in `key.pem` in that same directory. The server requires owner-only permissions on all four regular files. The certificate must be trusted by iPhone and valid for the hostname you enter. The app rejects redirects and uses normal system trust.

One option for a Mac and iPhone already on the same private Tailscale network uses [MagicDNS and HTTPS certificates](https://tailscale.com/docs/how-to/set-up-https-certificates). Limit access to your devices. **Issuing this certificate publishes the device and network DNS name in public certificate transparency logs.** Choose a suitable name first. Replace `recorder.example.ts.net` with the Mac’s full private DNS name.

```zsh
(
  umask 077
  cd "$HOME/.config/waxjot" || exit
  tailscale cert --cert-file=cert.pem --key-file=key.pem recorder.example.ts.net
  chmod 600 cert.pem key.pem project.key pairing.token
)
```

Renew file-based certificates before expiry and restart the server. [Tailscale’s certificate command](https://tailscale.com/docs/reference/tailscale-cli#cert) documents renewal. A private LAN with an existing trusted hostname and certificate also works. Avoid public listeners, tunnels that publish this service and proxies that log, cache or spool bodies.

### 4. Start and pair

From the checkout, this example enables **only Astra audio**. Substitute the Mac’s private IPv4 address for `$(tailscale ip -4)` when using your LAN.

```zsh
WAXJOT_ENABLE=1 WAXJOT_BIND="$(tailscale ip -4)" WAXJOT_ASTRA_ONLY=1 node Relay/server.mjs
```

On the iPhone, open **Settings → Transcription & notes**. Choose **GPT-6.3 Astra** for transcription and **ChatGPT plan** for notes. Tap **Connect ChatGPT** and authorize your own eligible account. Wait for its model list and choose a supported model and reasoning level. **Verify and save** stays disabled until plan access and the connection details are ready. Use the HTTPS origin, for example `https://recorder.example.ts.net:8443`, and the `wj_` code from `pairing.token`. Leave automatic processing off for the first test. Tap **Verify and save**, review where the audio and text will go, then tap **Save settings**. For a LAN connection, allow local network access when prompted. Stop the server with Control-C.

| Setting | Behavior |
| --- | --- |
| `WAXJOT_ENABLE=1` | Required for startup. |
| `WAXJOT_BIND` | One private IPv4 address. Defaults to `127.0.0.1` for Mac-only use. |
| `WAXJOT_PORT` | Defaults to `8443`. Accepts ports 1024 through 65535. |
| `WAXJOT_ASTRA_ONLY=1` | Restricts API usage to the app’s Astra audio task. |
| `WAXJOT_ALLOW_ASTRA_AUDIO=1` | Adds Astra audio to general mode when `WAXJOT_ASTRA_ONLY` is unset. |

## Limits and privacy

- The phone sends inline M4A sections of up to 8 MiB. Astra sections cover up to four minutes. GPT-Transcribe aims for one minute. Each adjacent cut can move by up to 60 AAC packets to land in a pause, so the maximum is 1,995 packets (63.840 seconds). The server checks the outer M4A layout and nominal movie time. Only the provider decodes the speech.
- [Astra audio](https://developers.openai.com/api/docs/guides/audio-understanding) uses streamed Responses, `store: false`, explicit caching with no breakpoints and at most 16,384 output tokens including reasoning. The relay sends keep-alives while waiting. Only a confirmed final answer is returned. A cancellation can still incur a charge for work already submitted.
- The relay holds temporary buffers in memory. It has no request log, recording store, upload queue, retry loop or Files API. Hosting and network infrastructure may have separate retention rules. OpenAI’s [API data controls](https://developers.openai.com/api/docs/guides/your-data) allow Responses content in abuse-monitoring logs for up to 30 days by default, with exceptions. The same table lists no standard abuse-monitoring or application-state retention for [file transcription](https://developers.openai.com/api/docs/guides/speech-to-text). ChatGPT plan data follows the connected account’s policies.
- Each running instance allows two concurrent jobs, 120 POST attempts per minute and up to 120 Astra audio sections, 480 GPT-Transcribe sections or 32 project text requests per 24-hour window. Astra input text has an aggregate 8 MiB allowance per window. Counters reset on restart and differ across worker instances. The project key’s hard spend limit protects across instances.

## Offline checks

```sh
node --test Relay/*.test.mjs
swift test --filter AstraTransportTests
node Relay/Tests/roundtrip.mjs
```

The last command requires Xcode with Swift 6.2 or newer. It builds isolated synthetic packet fixtures, tests actual Swift serialization and sends them through the local adapters with a fake provider. It checks one-frame clips, priming, shifted final sections, speaker labels and millisecond offsets. An additional generated tone has pauses on opposite sides of two minute marks. Both adapters must accept the resulting section longer than one minute. The suite opens no listener and uses no account. It does not establish real transcription quality, hosted authentication, certificate trust, streaming reliability on cellular networks or provider access.
