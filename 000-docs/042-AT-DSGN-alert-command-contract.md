# Alert command contract (`TEAMKB_ALERT_CMD`)

Status: contract and two commands shipped; callers move to it one by one
(install kit, "nothing wired to our box"). 2026-12-12.

## Why

The brain's scheduled jobs (backup, nightly compile, hold expiry, secret sweep,
retrieval eval) alerted only through the Intent Solutions alert floor on our
hosts. Another business has no alert floor, so an install there either alerted
nowhere or needed our library. One small contract lets every job alert the same
way on any server.

## The contract

```
$TEAMKB_ALERT_CMD <severity> <topic> <text>
```

| Argument | Meaning |
|---|---|
| severity | `info`, `high` or `critical` |
| topic | a short channel name, for example `sys-backups` |
| text | one line; never a secret and never memory content |

Exit 0 means the alert was accepted for delivery. Any other exit means it was
not; the caller logs that and carries on (an alert failure never changes a
job's own result).

Unset `TEAMKB_ALERT_CMD` means log only. Until a caller is moved, it keeps its
current path through the alert floor, so no job on our hosts goes quiet during
the move.

## The two commands

| Command | For | Accepts when |
|---|---|---|
| `bin/teamkb-alert-floor-adapter.sh` | our hosts | the alert floor delivered it, suppressed it as a duplicate, or logged it below its delivery threshold (routine events are audit-only by design) |
| `bin/teamkb-alert-webhook.sh` | any install | the URL in `TEAMKB_ALERT_WEBHOOK_URL` answered 2xx within 10 seconds |

The webhook sends `{"severity", "topic", "text", "content"}` as JSON, with the
same readable line in `text` and `content`. It never prints the URL, because
webhook URLs often embed their token. It has been tested against a local
receiver only, not against any particular chat or paging service.

## Proof

`scripts/test-alert-cmd.sh` (CI `shellcheck` workflow and the pre-push check):
the adapter against a stand-in floor (accepted statuses, refused status with
and without a floor exit code, usage errors, missing floor) and the webhook
against a local HTTP receiver (2xx, body shape, non-2xx, no URL, the URL never
printed). On our dev host the adapter sent one `info` self-test through the
real floor: `status=below_threshold`, exit 0, nothing delivered.

## Not done yet

Moved: `teamkb-backup.sh` (topic `sys-backups`; a set command replaces the
floor in either profile, and a customer install without one sends nothing). Still
to move: the compiler's nightly (`notify_estate`) and the box-only ops scripts as
they move into the registrar.
