# devin-rate-limit-retry

Resumes a Devin CLI session that stopped on the free-model rate limit. Devin prints the reset time and then waits for you to send a message; this plugin waits until that time and sends the message for you, once.

## Install

```bash
herdr plugin install TakashiAihara/herdr-plugins/devin-rate-limit-retry
```

Requires Herdr 0.9.3 or later and `bash`.

## What it does

When Devin hits the limit it stops with this right above its prompt, and does not retry by itself:

```text
 ▲ Something went wrong
   Reached free model rate limit. Upgrade to Max for higher limits, or switch to a different model. Your limit will reset in 24 seconds (at 07:16 UTC). Send a message to retry
```

Herdr then reports the pane as `done` (later `idle`). On every `pane.agent_status_changed` event the plugin checks, in order:

1. the pane's agent is `devin` and its status is `done` or `idle`
2. the prompt is empty (it still shows `Ask Devin to build features, fix bugs, or work on your code`), so nothing you typed is in the way
3. the block right above the prompt and the working-directory line is the rate-limit message, from `▲ Something went wrong` to `Send a message to retry`. The same words higher up, with other output below them, are an old message and are left alone.

It then waits in the background until the reset time shown (`at 07:16 UTC`) plus 5 seconds, reads the screen again, and only if the same message is still there sends:

```text
Rate limit reset; continue where you left off. (sent by the herdr plugin devin-rate-limit-retry)
```

The message says where it came from, so it does not read as something you wrote.

## How often it sends

The message stays on screen for a long time and Herdr reports the same pane several times while it does, so sending is limited:

- One message per rate-limit message: the pane and the reset time are claimed before the wait starts, and later events for the same message send nothing. If Devin hits the limit again after the retry, the new message has a later reset time and is retried again.
- At most 3 messages per pane per hour. A short reset that keeps failing stops there and is left for you.
- Nothing is sent if you resumed the pane yourself during the wait, typed something into the prompt, or the screen shows a different message by then.

## Limits

- It only works inside Herdr, and only for the free-model rate limit message above, in English. If Devin changes the wording or layout, the plugin stops acting and the pane waits for you, as it would without it.
- A reset time more than 30 minutes in the past is read as the same time the next day. A message left on screen that long before the plugin first sees it (for example, right after you install it) is retried only the next day; send a message yourself.
- The wait is a background process. If the machine or the Herdr server restarts during the wait, the retry is lost; the claim keeps later events for the same message from starting another, so send a message yourself.
- A failed send gives the claim back, so the next status event for the same message tries again, if one comes. Waits and failures are logged to `retry.log` in the plugin's state directory.

## Test

```bash
bash devin-rate-limit-retry/tests/hook_test.sh
```
