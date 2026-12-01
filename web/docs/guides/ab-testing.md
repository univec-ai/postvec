---
title: A/B test embedding models
description: Compare two synced embedding models on one source column before changing the model that serves search.
---

# A/B test embedding models

Keep the incumbent in production while you evaluate a challenger on the same source column. Each model has its own vector column and receives edits to the source as they arrive. Existing calls to `search()` and `search_with_vector()` serve the designated incumbent until you call `promote()`.

A conversion fill previews the vectors produced by an in-place conversion migration. Existing vectors are translated when the incumbent has a current vector. Fresh writes and any remaining gaps use the challenger's embedding route. If the incumbent has a write backlog, the challenger can re-embed those rows during gap backfill. Use `fill => 'embed'` to test a complete backfill through that route. For a native-model test, verify that both the document and query routes run the target model directly.

## Add a challenger

This workflow uses the PostgreSQL extension and a synced, non-chunked entry. Install or activate the challenger's query and document routes, and a converter if you want to seed from existing vectors.

```sql
SELECT postvec.add_model(
  'public.docs', 'body',
  model => 'challenger-model',
  vector_column => 'body_challenger',
  fill => 'convert',
  index_mode => 'auto'
);
```

The challenger inherits the incumbent's format, distance, text-search configuration and trigger mode. It needs a new vector column. Each write can produce embedding work for both entries. Check the index and storage requirements for both vectors before starting on a large table.

For conversion, find the fill in `postvec.migration_status()` by the returned registry ID. Wait for state `done`, then wait for the remaining gap backfill and jobs. If the seed fails, pass the `migration_id` from that row to `postvec.migration_abort(migration_id)` to stop conversion and backfill the remaining gaps from text. To test a fully re-embedded corpus after a partial conversion, discard and recreate the challenger with `fill => 'embed'`.

```sql
SELECT s.registry_id, s.model, r.is_primary, r.vector_column,
       s.backfill_mode, s.pending_jobs, s.dead_jobs, s.has_vector_index
FROM postvec.status() AS s
JOIN postvec.registry AS r ON r.id = s.registry_id
WHERE s.relation = 'public.docs' AND s.source_column = 'body';
```

Wait until cursor backfills and both queues have drained. Check failed jobs and verify vector coverage against non-NULL source rows before interpreting the scores. Re-drive failed work with `retry_dead_model('public.docs', 'body', 'challenger-model')` after correcting the cause.

## Compare a query set

Use the same query set, role and visible corpus for both models. Freeze writes for the measurement if you need repeatable results. `compare()` batches query embeddings per model and returns each arm's ordered semantic results. A failed embedding fails the comparison. Pass 1 to 128 queries and a `limit_n` of 1 to 100.

```sql
SELECT query_index, query, overlap_at_k, pks_a, pks_b
FROM postvec.compare(
  'public.docs', 'body',
  ARRAY['reset password', 'recover an account'],
  model_b => 'challenger-model',
  limit_n => 10
);
```

Omit `model_a` to use the incumbent. Overlap@k is the number of shared document keys divided by the requested k. Short lists can therefore have overlap below 1 even when they match. Use labelled relevance to decide which model retrieved more relevant documents. For example, with `relevance(query, pk_value)` holding one row per relevant document, compute recall at 10 for B:

```sql
WITH experiment AS (
  SELECT * FROM postvec.compare(
    'public.docs', 'body', ARRAY['reset password', 'recover an account'],
    model_b => 'challenger-model', limit_n => 10
  )
)
SELECT e.query_index,
       count(*) FILTER (WHERE r.pk_value = ANY(e.pks_b))::float8 / count(*) AS recall_at_10
FROM experiment AS e
JOIN relevance AS r USING (query)
GROUP BY e.query_index;
```

An administrator can grant the evaluation role EXECUTE on `postvec.compare(text,text,text[],text,text,integer,jsonb)`. The comparison uses the caller's access to the source rows.

To evaluate the hybrid search you serve in production, run paired `search_model()` calls with identical settings and each model name. Set `postvec.search_degrade_to_fts = off` for the evaluation transaction so failed query embeddings surface as errors. Use the same typed filter on each arm.

## Promote or discard

```sql
SELECT postvec.promote('public.docs', 'body', 'challenger-model');
SELECT postvec.disable_model('public.docs', 'body', 'incumbent-model');
```

Promotion requires a completed fill and an active target. Ordinary queued updates can finish after promotion.
Postvec reports any dead jobs on the target as a warning.

Promotion changes the default model and keeps both columns synced. You can promote the former incumbent again
before disabling it. Clients that supply their own query vectors should use `search_with_vector_model()` to pin the model until their
query embedder has switched. Equal dimensions can describe different vector spaces.

Disable the loser after the cutover. Its vector column stays on the table unless you pass `drop_column => true` and postvec owns it. To abandon the trial, disable the challenger by model. For a conversion in progress, abort the fill before disabling the donor.

By default, the extension builds lexical statistics per entry. After disabling an entry, check whether hybrid search still has the FTS index it needs. Disabling an entry removes its postvec-owned `postvec_fts_<id>` index. Run `migrate()` or change the embedding format after settling on a single live entry.
