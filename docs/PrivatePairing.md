# Pair a private WaxJot Site with an iPhone

Use this developer setup only for your own [owner-private ChatGPT Site](../Relay/README.md#owner-private-chatgpt-site). Pairing gives one iPhone access to that Site. It leaves recording, automatic processing and [ChatGPT plan access](ChatGPTSignIn.md) under separate controls. Skip pairing for local-only use.

## Before you start

- Install your own signed **Debug** build of WaxJot. The pairing screen is excluded from Release builds.
- Use a Mac and iPhone you trust. Connect the unlocked phone by cable and verify the intended device in Xcode. The helper targets the identifier you supply. It relies on Xcode’s paired-device connection, which can also use a wireless link. [Apple’s device command-line guide](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line)
- Use the exact HTTPS origin of your Site and its separate **Site service credential**. Keep the OpenAI project key on the Site. ChatGPT passwords, OAuth tokens and self-hosted relay codes do not belong here. The helper cannot issue or recover a Site credential.
- Wait until recording, transfers and processing are idle, then close WaxJot on iPhone. The helper needs a fresh launch to receive the app’s console messages. It never asks Xcode to terminate an existing app.

## Pair once

From the repository root on a Mac with Xcode 27, build the helper. Replace the two placeholder values with the device identifier shown in Xcode and your iPhone app’s bundle identifier from the [private build setup](../README.md#build-a-private-copy). These values identify the destination.

```sh
PAIR_DIR=$(mktemp -d /private/tmp/WaxJot-Pair-XXXXXX)
xcrun swiftc -parse-as-library Phone/PrivateHandoff.swift scripts/PairSite.swift \
  -o "$PAIR_DIR/PairSite"
DEVICE_ID='YOUR_DEVICE_IDENTIFIER'
BUNDLE_ID='YOUR_IPHONE_BUNDLE_ID'
"$PAIR_DIR/PairSite" --device "$DEVICE_ID" --bundle "$BUNDLE_ID" --container
```

1. Keep **Private setup** open on the iPhone. If you didn’t initiate this launch, choose **Cancel**.
2. Wait for `CONTAINER` and then `READY` on the Mac. The helper disables terminal echo. Supply **one line of JSON** to the running helper’s standard input, followed by Return. The two string fields are `origin` (the private Site’s HTTPS origin, with no path) and `serviceToken` (the Site’s 43-character service credential).
3. Use only a trusted, nonlogging input source. Keep both values out of shell commands, environment variables, source, files, screenshots, chat and the clipboard. **Never type them into a shell prompt.** If the helper times out or a shell prompt returns, stop and start a fresh pairing.
4. Wait for `PAIRED` and tap **Done** on iPhone. Open **Settings → Transcription & notes → Check connection** before enabling processing. The receipt confirms local storage. The connection check and API billing have [separate limits](OpenAI.md#connect-once).

To exercise only the authenticated connection, append `--probe` to the helper command. A successful check prints `CONTAINER` and `VERIFIED`, requests no credential and changes no settings. Close the app again before a later pairing.

## What the helper protects

The [Mac helper](../scripts/PairSite.swift) and [iPhone screen](../Phone/PrivateHandoff.swift) exchange fresh public keys through the launch arguments and paired console. Apple’s [CryptoKit HPKE](https://developer.apple.com/documentation/cryptokit/hpke) authenticates the sender and encrypts the transfer. The phone proves it has the matching private key before the Mac requests sensitive input. Trust depends on the Mac, Xcode pairing, device selection and signed app.

The container route copies only sealed packets into temporary directories. Each launch has unique packet names and keys. Both sides remove packets on completion or normal failure. An interrupted process can leave unreadable ciphertext behind. The phone requires a separate authenticated commit for the exact encrypted payload before calling [device-only Keychain storage](../Processing/PairedSite.swift). No meeting or model request is part of pairing.

**If confirmation is missing**, check the phone before trying again. A `RECEIPT_MISSING` result can mean the final response was lost after storage. **Forget private Site** removes the local connection. If a credential might have been exposed, revoke or rotate it at the Site and pair again.
