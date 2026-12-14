# devin-rate-limit-retry

Resumes a Devin CLI session that stopped on the free-model rate limit. Devin prints the reset time and then waits for you to send a message; this plugin waits until that time and sends the message for you, once.

It also resumes a session that stopped because the model returned no response (see below).

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/devin-rate-limit-retry
```

Requires Herdr 0.9.5 or later and `bash`.

## What it does

When Devin hits the limit it stops with this right above its prompt, and does not retry by itself:

```text
 ▲ Something went wrong
   Reached free model rate limit. Upgrade to Max for higher limits, or switch to a different model. Your limit will reset in 24 seconds (at 07:16 UTC). Send a message to retry
```

Herdr then reports the pane as `done` (later `idle`). On every `pane.agent_status_changed` event the plugin checks, in order:

1. the pane's agent is `devin` and its status is `done` or `idle`
2. the prompt is empty (it still shows `Ask Devin to build features, fix bugs, or work on your code`, or the start of it cut short with `…` in a narrow pane), so nothing you typed is in the way
3. the block right above the prompt and the working-directory line is the rate-limit message, from `▲ Something went wrong` to `Send a message to retry`. The same words higher up, with other output below them, are an old message and are left alone.

It then waits in the background until the reset time shown (`at 07:16 UTC`) plus 60 seconds (the screen shows only the minute), reads the screen again, and only if the same message is still there sends:

```text
Rate limit reset; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)
```

The message says where it came from, so it does not read as something you wrote.

## When the model returns no response

Devin can also stop with this right above its prompt:

```text
 ▲ Model returned no response
   The model ended its turn without a response. Send a message to continue.
```

The same checks apply (agent `devin`, status `done` or `idle`, empty prompt, this block right above the prompt). There is no reset time, so the plugin waits 60 seconds, reads the screen again, and only if the message is still there sends:

```text
The model returned no response; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)
```

The message carries no time to tell one stop from the next, so the claim for it is held only while it is handled: once the retry was sent (confirmed or not), or the message was gone after the wait, the next status event for that pane checks the screen again. If the no-response message is still the live block above an empty prompt, it is retried again, so a stop the retry does not cure gets up to 3 messages an hour. A retry that was typed but not submitted stays in the prompt, which stops the next one.

No-response retries have their own cap of 3 per hour, counted when each retry is sent or was not confirmed (a wait whose message is gone does not count). They do not use up the rate-limit retries, and the other way round.

Not checked on a real Devin pane: whether Devin shows this message for anything other than an empty model turn (for example a turn you cancelled).

## How often it sends the rate-limit retry

The message stays on screen for a long time and Herdr reports the same pane several times while it does, so sending is limited:

- One message per rate-limit message: the pane and the reset time are claimed before the wait starts, and later events for the same message send nothing. If Devin hits the limit again after the retry, the new message has a later reset time and is retried again.
- At most 3 retries started per pane per hour (counted when each wait starts). A short reset that keeps failing stops there and is left for you.
- Nothing is sent if you resumed the pane yourself during the wait, typed something into the prompt, or the screen shows a different message by then.

## Limits

- It only works inside Herdr, and only for the two messages above, in English. If Devin changes the wording or layout, the plugin stops acting and the pane waits for you, as it would without it.
- The screen shows only `HH:MM`, so a reset up to 6 hours ahead is waited for and any other time is read as already past (a message left on screen, often for hours) and retried after 60 seconds. A limit longer than 6 hours gets one early retry that fails; the claim then keeps that message from being retried again.
- The wait is a background process. If it is killed (the machine or the Herdr server restarts), the retry waits for the next status event for that pane, which starts a new wait once the old one is 2 minutes overdue.
- The claim is named by the pane and the reset time as shown (`07:16`) and is kept for 24 hours, so a message with the same reset time on the next day in the same pane is retried only if the previous day's claim is more than 24 hours old.
- The message is sent with `herdr agent prompt`, which submits the text and Enter together and waits (20 seconds at most) for Devin to start working or to stop at a dialog.
- If herdr refused it before typing anything (`agent_blocked`, `agent_not_found` or `server_not_running`), or the screen could not be read, the claim is given back, so the next status event for the same message tries again, if one comes.
- Any other failure (`agent_prompt_stalled`, `timeout`, or an error herdr reports some other way) may have come after the text was typed, so the claim is kept, nothing more is sent for that rate-limit message, and it counts toward the hourly cap; check the pane. (For the no-response message, see its section above.) The error is in `retry.log`. Each wait's outcome (sent, nothing sent and why, failed) is logged to `retry.log` in the plugin's state directory. A rate-limit or no-response message near the bottom of the screen whose layout is not recognized is reported in `herdr plugin log list --plugin takashiaihara.devin-rate-limit-retry`.

## Test

```bash
bash devin-rate-limit-retry/tests/hook_test.sh
```
