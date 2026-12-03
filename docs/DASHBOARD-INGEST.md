# Dashboard ingest and write-back contract

The cockpit daemon never talks to Notion. A scheduled job (the Cowork job) syncs in both directions through
two small HTTP endpoints on the daemon:

1. **Ingest**: the job reads the Secretary commitments from Notion and POSTs them to `/api/ingest`.
2. **Outbox**: local changes made in the dashboard (done, undone, mirrored as a ticket, due date changed) are queued in the daemon.
   The job polls them, applies each one to Notion, and acks them.

Run the sequence **drain the outbox, then ingest** on every pass.

## Requests

The daemon listens on `http://localhost:<port>` (the port from `cockpit daemon status`). Every request needs a
`Host` header of `localhost` or `127.0.0.1` (with or without port). Every `POST` also needs the header `x-tk: 1`.
Bodies are JSON. Errors are `{"error": "<message>"}` with status 400 (invalid input), 403 (guard) or 404.

## Ingest: `POST /api/ingest`

```json
{"source": "secretary",
 "items": [{"ext_id": "<Notion page id>", "title": "Send the offer", "status": "waiting",
            "account": "PSA", "project": "Portal", "due": "2026-12-05",
            "url": "https://www.notion.so/...", "done_at": "2026-12-01T09:00:00.000Z"}]}
```

Response: `{"ingested": <n>}`.

| Field | Required | Meaning |
|---|---|---|
| `source` | yes | A stable stream name; use `secretary`. `cockpit` is refused. |
| `ext_id` | yes | The Notion page id. Together with `source` it is the identity of the item (upsert). |
| `title` | yes | Display title. |
| `status` | no | `todo` (default), `doing`, `waiting` or `done`. |
| `account` | no | The related Notion project's **Client**. Created on first use. |
| `project` | no | The related Notion project's **Name**. |
| `due` | no | A date; must start with `YYYY-MM-DD`. |
| `url` | no | Link back to the Notion page. |
| `done_at` | no | ISO timestamp of completion; only used when `status` is `done`. The first one the daemon sees is kept. |

Secretary mapping:

- Status `Done` becomes `done`.
- Status `Waiting`, or Direction `Owed to me`, becomes `waiting`.
- Anything else becomes `todo`.

Rules:

- It is a **full-state upsert**: a field left out clears the stored value. Send every field on every pass.
- The whole batch is one transaction. One invalid item rejects the batch (400, the message names `item N`).
- An item that is already `done` when first seen earns no XP; an item that turns `done` later does.
- Send all items you want shown. Items the job stops sending are not removed.

## Outbox: `GET /api/outbox?source=secretary`

Returns the pending (unacked) rows, oldest first. `source` is optional and filters by stream.

```json
[{"id": 12, "source": "secretary", "ext_id": "<Notion page id>", "op": "done",
  "payload": {"previous": "waiting"}, "at": "2026-12-02T10:15:00.000Z"}]
```

What to do for each `op` (apply in the order returned):

| `op` | Cause | Payload | Write to Notion |
|---|---|---|---|
| `done` | The item (or its mirrored ticket) was finished in the cockpit. | `{"previous": "<status before>"}` | Set Status to Done on the page `ext_id`. |
| `undo` | The finish was undone. | `{"status": "<status to restore>"}` | Set the page back to the open state matching `status` (`todo`, `doing` or `waiting`; `waiting` is the Waiting status). `status` is the status recorded before the last `done`, or `todo` when unknown. |
| `due` | The due date was changed in the cockpit and the project's due-date mode is `write_back`. | `{"due": "2026-12-09" or null, "previous": "<due before>" or null}` | Set the Due property of the page `ext_id` to `due`; clear it when `due` is null. A newer `due` row of the same item replaces a pending one, so apply the rows as they come. |
| `mirror` | The item was mirrored as a local ticket. | `{"ticket": "KEY-12"}` | Optional and informational. Minimal handling: add the ticket key to a text property or as a comment on the page. It is safe to ack without writing anything. |

Then ack what was applied. Rows the job could not apply stay pending; the next pass retries them.

If a Notion page no longer exists, ack its rows anyway so the queue does not block.

Collapsing: a pending `done` followed by a local `undo` (or the reverse) before the job has acked removes the pending
row instead of adding a second one, because the net effect on Notion is nil. A repeated op for an item that is
already pending is dropped. Other ordering is preserved. Only `done` and `undo` collapse: a pending `due` neither
removes nor is removed by them. A new `due` row replaces the pending `due` row of the same item (the last date wins).

## Ack: `POST /api/outbox/ack`

```json
{"ids": [12, 13]}
```

Response: `{"acked": <n>}`, the number of rows that were pending and are now acked. The call is idempotent: ids that
are already acked or unknown are ignored (they count as 0, not as an error). `ids` must be an array of integers
(400 otherwise); an empty array is allowed.

## The status guard

While an item has at least one **unacked** `done` or `undo` outbox row, ingest does not overwrite its `status` (nor
`done_at`): the local state wins until Notion has caught up. Once the rows are acked, the next ingest sets the status
from Notion again. This prevents a stale read of Notion, made before the write-back, from reverting a local change.
Pending `mirror` and `due` rows do not freeze the status.

## The due guard

While an item has an **unacked** `due` outbox row, ingest keeps the stored `due` and ignores the one sent. All other
fields (title, account, project, url) still update, and once the row is acked the next ingest sets `due` from Notion
again. Due dates changed in the `override` or `local_only` mode are never sent to Notion: they live in a separate local
field that ingest never reads or writes, so the dashboard keeps showing them whatever the job sends.

Consequence for the job: drain and ack the outbox **before** ingesting, so the ingest that follows already reads
the written values.
