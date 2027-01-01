# Using a ChatGPT plan for text in WaxJot

WaxJot can use an eligible **ChatGPT Plus or Pro** account for notes and questions about written meetings. You can leave cloud audio off. Signing in alone sends no meeting text. A request you approve can use plan allowances or credits. [OpenAI’s eligibility and permissions guide](https://developers.openai.com/siwc/quickstart)

**Audio uses a separate service.** The ChatGPT plan preview excludes audio input, uploads to the Files API and transcription. Enabling the separate cloud audio option routes recordings through your paired relay to a separately billed OpenAI API project. A ChatGPT plan credential never belongs on that relay. [Preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)

## Connect on iPhone

1. In WaxJot Settings, open **ChatGPT account** and tap **Continue with ChatGPT**. Use the iOS sign-in window to choose your OpenAI account and workspace. Never enter your password into WaxJot or paste an access token.
2. Review what OpenAI asks you to grant. If you decline plan usage, you can still use local features. If signed in without permission, choose **Review plan permissions** to ask again.
3. Check the account label. WaxJot loads that account’s model list when you sign in, switch accounts or renew a token. It shows listed models in the order OpenAI supplies. Use **Refresh model list** to update it manually. A paused connection offers **Check ChatGPT access**. [Model catalog and inference](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)
4. Open **Transcription & notes**. In **Notes & Ask**, choose a ChatGPT model and its reasoning level. For a paired private Site, the transcription model and reasoning controls apply separately to the audio API. Where provider choices are available, select **On iPhone** for transcription to send text alone. Leave automatic processing off to review each meeting first.
5. Only share meeting text when everyone agrees. Use [Manage usage](https://chatgpt.com/settings/usage) to check app-specific limits and your plan balance. A limit or workspace restriction can still prevent requests. [Errors and recovery](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)

Each saved registration has its own number, even when accounts use the same email. Choosing a saved account opens a fresh sign-in. Switching or signing out invalidates the local approval for that session. Signing out attempts remote revocation, clears local tokens and retains the registration for a later sign-in. **Forget this account** removes that saved mapping. If revocation can’t be confirmed, disconnect WaxJot in ChatGPT settings. [Accounts and sessions](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions)

## Model and reasoning choices

WaxJot checks the chosen model and reasoning level against the signed-in account before sending meeting text. If a refresh removes either choice, review the settings and approve another available combination. WaxJot never switches a ChatGPT request to API billing.

The picker uses the model’s reported reasoning levels. When the catalog omits those details for GPT-6.3 Astra, WaxJot offers its [documented fixed levels](https://developers.openai.com/api/docs/models/gpt-6.3-astra). For other models without recognized levels, **Model default** leaves reasoning out of the request. If your saved model now offers only its default, tap **Choose a level**, select **Model default** and review the change before saving.

Build 10 stored a successful Astra check as a single display name. Existing approvals keep that model until the next catalog check. Opening the picker requests the full list once for these older accounts, including accounts that previously lacked Astra. This check sends no meeting content.

## Recover access without resending a meeting

If an earlier version saved “Transcript saved. The service returned an unexpected response,” open the meeting and select **Generate notes**. The text step can use an existing transcript even when the original audio has expired. WaxJot handles successful ChatGPT replies that arrived without a Content-Type header. It still requires a complete answer and rejects an unexpected declared format.

If ChatGPT declines access to a request or the model check fails after token renewal, WaxJot keeps the account signed in and pauses new plan requests. The pause survives restarting the app. Open **ChatGPT account** and tap **Check ChatGPT access**. This verifies the connection and retrieves available models. It sends no audio or transcript and never repeats the previous request.

After a successful check, review the model and reasoning in **Transcription & notes**. If they are still available, return to the saved transcript and choose **Generate notes** or ask the question again when ready. If the connection is revoked or the token refresh is rejected permanently, sign in again using the saved account. [OpenAI’s connection recovery guide](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)

## Implementation and boundaries

This is an implementation of OpenAI’s [open-source registration flow](https://developers.openai.com/siwc/token-sharing-open-source/sign-in) for a personal, locally running app. OpenAI [includes local personal projects](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt) and [separately addresses paid and remotely hosted apps](https://developers.openai.com/siwc/token-sharing-open-source). Check eligibility before changing the distribution model.

- [The sign-in window](../Phone/ChatGPTBrowser.swift) uses Apple’s [ASWebAuthenticationSession](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession). A temporary listener accepts only an IPv4 loopback callback on `127.0.0.1`, an ephemeral port and the fixed `/auth/callback` path. It closes on completion, cancellation or timeout. OpenAI’s [conventional mobile integration](https://developers.openai.com/siwc/native-mobile) describes registered HTTPS links. The OSS instructions require a loopback redirect. This specific iPhone combination still needs a live sign-in test.
- [The OAuth request](../Phone/ChatGPTOAuth.swift) uses a saved random installation ID and fresh state, nonce and S256 PKCE for every attempt. [Identity verification](../Phone/ChatGPTIdentity.swift) uses Apple Security to verify RS256 against OpenAI’s signing keys, then checks issuer, audience, times, nonce and returning subject. [The service](../Phone/ChatGPTService.swift) checks the token response for both direct plan permission and resource invocation. Only a listed model can enable plan access.
- [Device storage](../Phone/ChatGPTKeychain.swift) keeps account credentials in the iPhone Keychain with [device-only, after-first-unlock protection](https://developer.apple.com/documentation/security/ksecattraccessibleafterfirstunlockthisdeviceonly). This allows already approved work after the phone locks again. Credentials stay out of the Watch, text backups, activity logs and error messages.
- [The account coordinator](../Phone/ChatGPTAccount.swift) serializes token rotation and exposes a random local approval identifier. A reconnect issues a new identifier. Callers should recheck it immediately before sending anything. Keep bearer tokens in memory only. Never share authorization URLs, which can include a returning account hint.
