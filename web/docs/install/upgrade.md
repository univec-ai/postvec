---
title: Upgrade
description: Coordinating package files, PostgreSQL restart and ALTER EXTENSION for PostgreSQL 16, 17 and 18.
---

# Upgrade

Back up the database and pause application traffic. Install the matching CLI and extension [packages](/download), restart PostgreSQL and update the extension in each database that uses it. The worker pauses until the SQL and library versions match.

<PgSnippet id="upgrade-packages" />

The example updates `app`. Repeat the SQL update and health check for each database before resuming traffic.

To update the models separately, use `postvec model upgrade NAME...`. It preserves each model's activation state. The `--all` option skips withdrawn models.

## Containers

For the same PostgreSQL major, start the new image with the existing volume. Run the update in each database, then run `postvec-healthcheck`.

```sql
ALTER EXTENSION postvec UPDATE;
```

A PostgreSQL major change requires `pg_upgrade` or dump and restore.

## Inference nodes

[postvec-server](/docs/server/) nodes are built from the same release and
speak the extension's wire contract. A remote-mode upgrade therefore
installs the matching node package on every node in the same window:
restart one node at a time and wait for `/ready` to return 200 before the
next ([fleet](/docs/server/fleet)). `postvec-server status` prints the
version of every member, which names a node that was skipped.

## Rollback

Restore the pre-upgrade backup or follow the release's rollback instructions.

## 0.6.0 to 0.7.0

The update adds [A/B testing](/docs/guides/ab-testing) to the PostgreSQL extension. Check that both columns return `0.7.0` before using `add_model()`, `compare()` or `promote()`.

```sql
SELECT postvec.version() AS binary,
       extversion
  FROM pg_extension
 WHERE extname = 'postvec';
```

Existing vector columns keep their original comments. See [column ownership](/docs/reference/sql#column-ownership) before removing a column or finishing a migration started on 0.6.0.

### Check existing columns

Earlier cursor scans could skip rows with integer, numeric, floating-point, date or time keys and key types outside `pg_catalog`. An in-place update restarts unfinished scans for synced, unchunked entries with zero dead jobs. After a direct restore or a completed scan, check for missing vectors. Replace the table and column names with yours.

```sql
SELECT count(*) AS missing
  FROM public.docs
 WHERE body IS NOT NULL AND body_semantic IS NULL;
```

If gaps remain after the queue drains, resolve [dead jobs](/docs/guides/retry) first. For a synced column, an administrator can restart the scan for missing vectors. Check the returned model and [monitor progress](/docs/guides/status).

```sql
UPDATE postvec.registry
   SET backfill_mode = 'cursor', backfill_watermark = NULL
 WHERE table_schema = 'public' AND table_name = 'docs'
   AND source_column = 'body' AND vector_column = 'body_semantic'
   AND state = 'active' AND trigger_mode <> 'none' AND chunking = 'none'
RETURNING id, model;
```

For observed columns, a scan embeds every missing row. For chunked entries, refresh only documents missing chunks. Run the coverage check on managed installations as well.

### Check older key triggers

Existing registrations retain their original triggers. For composite keys, changing only a key's spelling (such as `1.0` to `1.00`) can leave jobs referencing the earlier spelling. For keys with operators outside `pg_catalog`, include the operator schema in `search_path` for statement triggers.

If restore fails on `postvec_pk_<id>`, recreate the trigger from the archive with the key type's schema on the search path. Requeue any rows written while the trigger was missing. `add_model()` and `promote()` require working sync triggers.

To replace older triggers on a single synced entry, drain the queue, record trigger settings, disable sync with `disable()` and [adopt the existing column](/docs/guides/adopt) again. Disabling clears queued work. Restore any custom trigger modes and refresh stale rows separately. With several active models, retire the affected model and add it again in a new column with `fill => 'embed'` to refresh every row.
