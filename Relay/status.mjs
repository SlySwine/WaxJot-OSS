// No browser storage, client script, file upload, external fonts or analytics.
export function statusPage(connected) {
  return `<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex,nofollow">
<title>WaxJot · Private connection</title>
<style>
:root{color-scheme:dark;--paper:#faf8f3;--shade:#b8b7b8;--ink:#0c0c0e;--line:#303033;--wax:#ff8b44}
*{box-sizing:border-box}body{background:var(--ink);color:var(--paper);margin:0;font:16px/1.55 -apple-system,BlinkMacSystemFont,system-ui,sans-serif}
main{max-width:47rem;margin:auto;padding:clamp(1.5rem,6vw,4rem) clamp(1.5rem,5vw,3rem)}
header,footer,.brand{display:flex;align-items:center;justify-content:space-between;gap:.65rem}
header{padding-bottom:2.8rem}svg{height:2.4rem;width:2.4rem;fill:var(--wax)}
.brand{font-weight:720;font-size:1.4rem;letter-spacing:-.04em}
small,dt,footer,p{color:var(--shade)}small,footer{font-size:.91rem}
h1{font-size:clamp(2.35rem,7.3vw,3.8rem);line-height:1.04;letter-spacing:-.055em;margin:.75rem 0 1rem;text-wrap:balance}
p{margin:.7rem 0 1.4rem;text-wrap:pretty;max-width:36rem}
i{display:inline-block;width:.53rem;height:.53rem;margin-right:.5rem;background:var(--wax);border-radius:100%}
strong,a{color:var(--wax)}a{text-underline-offset:.2rem}strong{font-size:.95rem;font-weight:580}
dl{margin:2.3rem 0 2rem}dl>div{border-top:1px solid var(--line);display:flex;justify-content:space-between;padding:1rem 0;gap:.4rem 1rem}
dl>div:last-child{border-bottom:1px solid var(--line)}dd{margin:0;font-weight:560;text-align:right}
footer{border-top:1px solid var(--line);margin-top:2.5rem;padding-top:1.5rem;flex-wrap:wrap}
@media(max-width:480px){dl>div{display:block}dd{text-align:left}header{padding-bottom:2rem}}
</style></head>
<body><main>
<header><div class="brand">
<svg aria-hidden="true" viewBox="191 188 845 850"><path fill-rule="evenodd" d="M655 195C797 195 768 311 913 354C983 381 1010 449 997 535C987 602 1022 632 1022 693C1022 799 932 804 887 888C851 969 814 988 744 1000C665 1016 621 1042 532 994C458 931 432 956 371 931C314 909 286 873 274 797C266 718 203 705 207 607C207 523 288 502 303 412C326 304 378 276 446 271C547 267 551 195 655 195Z${[0,246].map(x=>'M'+(512+x)+' 641c-57 0-99-36-99-91 0-60 48-105 103-105 67 0 105 52 105 115 0 115-85 203-174 234-30 10-45-26-24-39 55-31 85-65 89-114Z').join('')}"/></svg>WaxJot</div>
<small>Private connection</small></header>
<strong><i></i>${connected ? 'API key configured' : 'Waiting for your API key'}</strong>
<h1>${connected ? 'Transcription is set up.' : 'Connect your OpenAI project.'}</h1>
<p>${connected ? 'Open WaxJot on iPhone to check the connection and choose when recordings can be sent. This page does not test your balance or model access.' : 'Connect a project key through OpenAI Developers. Until then this service declines all recordings. You can still record with your Watch and save temporary audio on your iPhone.'}</p>
<dl><div><dt>Audio transcription</dt><dd>GPT-6.3 Astra or GPT-Transcribe</dd></div>
<div><dt>Astra reasoning</dt><dd>Choose on iPhone · Low to Max</dd></div>
<div><dt>Notes and questions</dt><dd>ChatGPT plan · Text only</dd></div>
<div><dt>Recording storage here</dt><dd>None</dd></div></dl>
<p>With the latest iPhone app, voice memos expire 30 days after recording unless you choose Keep. Your Watch clears its copy after transfer. OpenAI may retain API content in monitoring logs for up to 30 days, with exceptions. Get everyone’s permission before recording and sharing.</p>
<footer><a href="https://platform.openai.com/settings/organization/billing/overview" rel="noreferrer">Review API billing</a><a href="https://developers.openai.com/api/docs/guides/your-data" rel="noreferrer">OpenAI data controls</a></footer>
</main></body></html>`
}
