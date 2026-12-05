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
SELECT query_index, query, overlap_at_k, rbo_at_k, pks_a, pks_b
FROM postvec.compare(
  'public.docs', 'body',
  ARRAY['reset password', 'recover an account'],
  model_b => 'challenger-model',
  limit_n => 10
);
```

Omit `model_a` to use the incumbent. Overlap@k divides the number of shared document keys by the requested k. Short lists can score below 1 even when they match. `rbo_at_k` measures agreement in rank order by weighting prefix overlaps with weights `0.9^(depth - 1)` and dividing by the sum of those weights. Depth runs through the longer returned list, up to k. Depths beyond 30 carry less than 5% of the weight at k=100. Two identical nonempty lists score 1. Two empty lists score 0.

Pass a label table with a one-based whole-number `query_index` for the query's position in this call. For a single-column key, use its own type or a compatible PostgreSQL type. For example, a `bigint` label of `1` matches a `numeric` key of `1.00`. You can also use `text` or `varchar` with the exact key returned by search, including lowercase letters in rendered UUIDs. Use this text form for composite keys. Give each query and document pair one row with a non-NULL key. The optional `grade` defaults to 1 when absent. Use a numeric column containing whole numbers from 0 to 2147483647. Zero means irrelevant, and a higher grade means more relevant.

```sql
CREATE TEMP TABLE relevance (
  query_index bigint,
  pk_value bigint,
  grade integer NOT NULL CHECK (grade >= 0),
  PRIMARY KEY (query_index, pk_value)
);
INSERT INTO relevance VALUES (1, 42, 2), (1, 73, 1), (2, 73, 1);

SELECT query_index, recall_at_k_a, recall_at_k_b, ndcg_at_k_a, ndcg_at_k_b
FROM postvec.compare(
  'public.docs', 'body', ARRAY['reset password', 'recover an account'],
  model_b => 'challenger-model', limit_n => 10, labels => 'relevance'
);
```

Recall divides the number of retrieved keys with positive grades by the number of labelled keys with positive grades for the query. nDCG discounts each grade by `log2(rank + 1)` and divides the total by the best possible discounted total at k. An unlabelled key has grade zero. All four relevance scores are NULL for a query with no positive labels. Labels outside the batch are ignored. When you use a filter or row-level security, scope the labels to the corpus being evaluated. Every visible positive label in the batch contributes to the denominator.

An administrator can grant the evaluation role EXECUTE on `postvec.compare(text,text,text[],text,text,integer,jsonb,regclass)`. The comparison uses the caller's access to the source rows and labels.

To evaluate the hybrid search you serve in production, run paired `search_model()` calls with identical settings and each model name. Set `postvec.search_degrade_to_fts = off` for the evaluation transaction so failed query embeddings surface as errors. Use the same typed filter on each arm.

## Measured conversion example

We compared GTE-large-en-v1.5 with Arctic-embed-l-v2.0 using BEIR test relevance labels and exact cosine search. The converted arm used the production GTE-to-Arctic converter for document vectors. Both Arctic arms used native Arctic query embeddings of unprefixed text. Postvec's local gRPC route does not apply query templates. A search of the converter research repository's dataset inventory and text files found no SCIDOCS or FiQA entries. Membership in the original training export remains unverified.

Each score triple gives nDCG@10, recall@10 and recall@100. The gap uses the measured native Arctic nDCG@10 as its baseline.

| Dataset and native precision | GTE | Converted Arctic | Native Arctic | nDCG@10 gap |
| --- | --- | --- | --- | ---: |
| SCIDOCS, FP32 | 0.2634 / 0.2816 / 0.5862 | 0.1838 / 0.1956 / 0.4288 | 0.1860 / 0.1993 / 0.4272 | -1.18% |
| FiQA, FP16 | 0.6316 / 0.7266 / 0.9122 | 0.4487 / 0.5140 / 0.7743 | 0.3829 / 0.4442 / 0.7164 | +17.17% |

Snowflake's model card reports 0.2024 for SCIDOCS and 0.4549 for FiQA and shows prefixed queries in its reference recipe. The FiQA gap depends on the lower native baseline measured in this run. The effects of the query prefix and FP16 precision were unmeasured. [Arctic model card](https://huggingface.co/Snowflake/snowflake-arctic-embed-l-v2.0/blob/ac6544c8a46e00af67e330e85a9028c66b8cfd9a/README.md)

GTE led both fills on both headline datasets and on the SciFact and NFCorpus smoke runs. The Quora attempt stopped before scoring. Its corpus texts were likely seen in converter training.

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
