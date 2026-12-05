---
title: A/B test embedding models
description: Compare two synced embedding models on one source column, then promote or discard the challenger.
---

# A/B test embedding models

`add_model()` keeps a second embedding model in sync on the same text column. Each model has its own vector column and receives later edits. `search()` and `search_with_vector()` read the incumbent, the registry row with `is_primary`, until `promote()` moves that flag.

The calls below are extension-only, from postvec 0.7.0 onward. They apply to a synced column that is not chunked. Chunked entries stay on one model.

## Install

`add_model`, `compare` and `promote` ship in release 0.7.0-1. `ghcr.io/univec-ai/postvec:0.7.0-1-pg18-local` is the PostgreSQL 18 image for that release. PostgreSQL 16 and 17 use `pg16` and `pg17` in that position. File names on the install pages come from the release the site is published with. When those pages name an older file, install the 0.7.0-1 CLI and extension packages from the same release as that image.

A fresh 0.7.0 image creates the extension on first initialization of an empty volume. `SELECT postvec.version();` returns `0.7.0`, and `pg_extension.extversion` matches it. A package install uses the [package](/docs/install/packages) steps with the 0.7.0-1 filenames, then [`postvec setup`](/docs/install/setup). Install `postvec-cli` and the extension package from that release together. The extension package depends on that CLI.

A database already on 0.6.0 gets the functions from the [0.6.0 to 0.7.0 upgrade](/docs/install/upgrade). Install the 0.7.0-1 CLI and extension together before `ALTER EXTENSION postvec UPDATE`.

## Demo

This walkthrough uses PostgreSQL 18, the bundled [MiniLM](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2) model as the incumbent and public `baai-bge-base-en-v1.5` as the challenger. BGE-base is a 768-dimension embedder, MIT licensed, about 437 MB. The sample is six rows. `compare()` runs the same two queries on both models.

This demo needs Docker. The model pull downloads about 437 MB.

```bash
docker run -d --name postvec-ab \
  -e POSTGRES_PASSWORD=demo \
  -e POSTGRES_USER=app \
  -e POSTGRES_DB=app \
  -e POSTVEC_EMBEDDED_MODELS=sentence-transformers-all-minilm-l6-v2,baai-bge-base-en-v1.5 \
  ghcr.io/univec-ai/postvec:0.7.0-1-pg18-local
```

The image requires `POSTGRES_PASSWORD` to create the `app` role. Later sessions use `docker exec` and do not prompt for it. The local image loads the models named in `POSTVEC_EMBEDDED_MODELS`. The default is MiniLM alone. Until BGE-base is activated, the engine log can show `model "baai-bge-base-en-v1.5" has no descriptor under models/<backend>/`. PostgreSQL still accepts connections.

Pull installs the challenger deactivated. Activate marks it enabled, and the engine loads it on its next start.

```bash
docker exec postvec-ab postvec model pull baai-bge-base-en-v1.5 --yes --timeout 20m
docker exec postvec-ab postvec model activate baai-bge-base-en-v1.5 --yes
docker inspect --format '{{.State.Health.Status}}' postvec-ab
```

Wait until that status is `healthy`. `postvec.models` then lists both models. `vector_dims(postvec.embed('ping', 'baai-bge-base-en-v1.5')::vector)` returns 768.

### Enable the column

Open a session and stay in it through the comparison. The discard and promotion sections say when to close it and open a new one. `\q` returns to the shell.

```bash
docker exec -it postvec-ab psql -U app -d app
```

```sql
CREATE TABLE docs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  body text
);

SELECT postvec.enable(
  'public.docs', 'body',
  model => 'sentence-transformers-all-minilm-l6-v2'
);

INSERT INTO docs (body) VALUES
  ('the password reset email arrives within a minute'),
  ('recover an account from the sign-in page'),
  ('quarterly revenue guidance was raised after subscriptions grew'),
  ('the office plants need water twice a week'),
  ('the vector index is rebuilt after a model change'),
  ('subscription invoices go out on the first of the month');
```

Vectors fill after the insert commits. Wait until MiniLM's `pending_jobs` is 0, `dead_jobs` is 0 and every `body_semantic` value is filled:

```sql
SELECT count(*) FILTER (WHERE body_semantic IS NOT NULL) AS filled,
       count(*) AS total
  FROM docs;

SELECT model, backfill_mode, pending_jobs, dead_jobs
  FROM postvec.status()
 WHERE relation = 'public.docs';
```

On this image that is usually a few seconds. `backfill_mode` for the incumbent stays `queue`.

### Choose a fill

`fill => 'embed'` re-embeds the source text with the challenger. `backfill_mode` stays `cursor` while the worker walks the primary keys. `done` means that walk has passed the last key. Jobs already queued can still be waiting, so a `done` row can show pending work and an empty vector column.

`fill => 'convert'` translates incumbent vectors that already exist, through a converter from the incumbent space into the challenger space. Rows the incumbent has not embedded yet and later writes use the challenger's embed route. `add_model()` returns the challenger's registry id. A convert fill records a seed in `postvec.migrations`. `migration_status()` takes a migration id, and each row includes `registry_id`. Keep the id `add_model()` returned and select that seed before you check it or abort it. In psql, `\gset` stores the id:

```sql
SELECT postvec.add_model(
  'public.docs', 'body',
  model => 'baai-bge-base-en-v1.5',
  vector_column => 'body_bge',
  fill => 'convert'
) AS registry_id \gset

SELECT migration_id, registry_id, state
  FROM postvec.migration_status()
 WHERE registry_id = :registry_id;
```

Skip that block in this demo. MiniLM and BGE-base have no converter, so the `add_model()` call raises `postvec: no convert path from "sentence-transformers-all-minilm-l6-v2" to "baai-bge-base-en-v1.5"; use fill => 'embed'` and adds no column. There is then no seed to look up. When a converter exists, the second statement returns one migration row for the registry id just returned. Two convert registrations of the same model name return two migration ids, and the predicate above keeps one of them. If the seed fails, pass its `migration_id` to `postvec.migration_abort(migration_id)`. Abort stops conversion and embeds the remaining gaps from text. Seed state `done` can appear in the same step that starts the gap cursor, before that cursor enqueues the rows the converter skipped.

Either fill is ready when four conditions hold together. The seed, when there is one, is `done`. The challenger's `backfill_mode` is `done`. Its `pending_jobs` and `dead_jobs` are 0. Every non-NULL source row has a challenger vector.

Use convert when `postvec.models` lists a converter for that pair, which is how the [measured GTE to Arctic run](#measured-conversion) filled its challenger. The demo below uses embed.

```sql
SELECT postvec.add_model(
  'public.docs', 'body',
  model => 'baai-bge-base-en-v1.5',
  vector_column => 'body_bge',
  fill => 'embed'
);
```

The challenger copies the incumbent's distance, text-search configuration and trigger mode. The vector column is new, so count the extra storage before you start on a large table. `index_mode` stays `manual`. Build an ANN index later with `create_vector_index_model('public.docs', 'body', 'baai-bge-base-en-v1.5')` if you want one. Each write can enqueue work for both models.

Wait until the four conditions hold. On this sample, `bge_filled` equals `total`:

```sql
SELECT s.model, r.is_primary, s.dim, s.backfill_mode,
       s.pending_jobs, s.dead_jobs
  FROM postvec.status() AS s
  JOIN postvec.registry AS r ON r.id = s.registry_id
 WHERE s.relation = 'public.docs' AND s.source_column = 'body'
 ORDER BY r.is_primary DESC;

SELECT count(*) FILTER (WHERE body_bge IS NOT NULL) AS bge_filled,
       count(*) AS total
  FROM docs;
```

`retry_dead_model('public.docs', 'body', 'baai-bge-base-en-v1.5')` requeues the challenger's dead jobs after the cause is fixed.

### Compare

`compare()` embeds each query with both models and returns each arm's semantic ranking. It sees the rows the caller can see. A failed query embedding fails the call. Pass 1 to 128 queries and a `limit_n` from 1 to 100. Omit `model_a` to score the incumbent against `model_b`.

The role that runs it needs `EXECUTE` on `postvec.compare(text, text, text[], text, text, integer, jsonb, regclass)` and on `search()`. The container user `app` can run it. A restricted role needs the grant.

```sql
SELECT query_index,
       round(overlap_at_k::numeric, 4) AS overlap,
       round(rbo_at_k::numeric, 4) AS rbo,
       pks_a, pks_b
  FROM postvec.compare(
         'public.docs', 'body',
         ARRAY['reset a forgotten password', 'revenue and subscription invoices'],
         model_b => 'baai-bge-base-en-v1.5',
         limit_n => 3
       );
```

`pks_a` is MiniLM and `pks_b` is BGE-base. Overlap@k divides the number of shared keys by the requested k, so a short list can score below 1 when the two lists match. `rbo_at_k` weights prefix overlap by `0.9^(depth - 1)` and divides by the sum of those weights. Depth runs through the longer returned list, up to k. Two identical non-empty lists score 1. Two empty lists score 0. Without a label table the recall and nDCG columns are null.

A label table has a one-based whole-number `query_index` for the query's position in this call. For a single-column key, use the key's own type or a compatible PostgreSQL type: a `bigint` label of `1` matches a `numeric` key of `1.00`. `text` or `varchar` matches the exact key text `search()` returns, including lowercase letters in rendered UUIDs. Use that text form for composite keys and for a key that has no btree primary key. A typed label uses the primary key's equality and needs a btree primary key. Give each query and document one row. `grade` defaults to 1. A numeric grade is a whole number from 0 to 2147483647. Zero is irrelevant and a higher grade is more relevant.

```sql
CREATE TEMP TABLE relevance (
  query_index bigint,
  pk_value bigint,
  grade integer NOT NULL CHECK (grade >= 0),
  PRIMARY KEY (query_index, pk_value)
);

INSERT INTO relevance VALUES
  (1, 1, 2), (1, 2, 1),
  (2, 3, 2), (2, 6, 1);

SELECT query_index,
       round(recall_at_k_a::numeric, 4) AS recall_a,
       round(recall_at_k_b::numeric, 4) AS recall_b,
       round(ndcg_at_k_a::numeric, 4) AS ndcg_a,
       round(ndcg_at_k_b::numeric, 4) AS ndcg_b
  FROM postvec.compare(
         'public.docs', 'body',
         ARRAY['reset a forgotten password', 'revenue and subscription invoices'],
         model_b => 'baai-bge-base-en-v1.5',
         limit_n => 3,
         labels => 'relevance'
       );
```

Recall divides retrieved keys with a positive grade by the labelled keys with a positive grade. nDCG discounts each grade by `log2(rank + 1)` and divides by the best discounted total at k. An unlabelled key has grade zero. All four relevance scores are null when the query has no positive labels. Labels outside the batch are ignored. With a filter or row-level security, label only the corpus the caller can see. Every visible positive label in the batch counts in the denominator.

On this six-row sample with `limit_n => 3`, the first query ranks 1, 2, 5 on both models. The second query ranks 6, 3, 4 on MiniLM and 6, 3, 1 on BGE-base. Recall is 1 on both arms. nDCG matches because the positive keys occupy the same ranks.

| query_index | overlap | rbo | pks_a (MiniLM) | pks_b (BGE-base) | recall_a | recall_b | ndcg_a | ndcg_b |
| --- | ---: | ---: | --- | --- | ---: | ---: | ---: | ---: |
| 1 | 1.0000 | 1.0000 | 1, 2, 5 | 1, 2, 5 | 1.0000 | 1.0000 | 1.0000 | 1.0000 |
| 2 | 0.6667 | 0.9004 | 6, 3, 4 | 6, 3, 1 | 1.0000 | 1.0000 | 0.8597 | 0.8597 |

To score the hybrid ranking you serve in production, call `search_model()` twice with the same settings and one model name each. Set `postvec.search_degrade_to_fts = off` for that transaction so a failed query embedding is an error. Use the same filter on both arms.

### Discard the challenger

To keep MiniLM, disable BGE-base and commit. Run this block or the promotion block, not both. Each one starts from the filled pair, with MiniLM still `is_primary` and both models active. If a conversion is still `running` or `failed`, abort that migration id first. `drop_column => true` drops the vector column when postvec created it.

```sql
BEGIN;

SELECT postvec.disable_model(
  'public.docs', 'body',
  'baai-bge-base-en-v1.5',
  drop_column => true
);

SELECT model, is_primary, state
  FROM postvec.registry
 WHERE table_name = 'docs' AND state <> 'disabled';

COMMIT;
```

Inside the transaction the registry query returns one row: `sentence-transformers-all-minilm-l6-v2`, with `is_primary` true. `COMMIT` keeps that result, and `search()` still reads MiniLM. Leave the session and open a new one. The same query returns that one row. Skip the promotion block after this commit.

```sql
\q
```

```bash
docker exec -it postvec-ab psql -U app -d app
```

```sql
SELECT model, is_primary, state
  FROM postvec.registry
 WHERE table_name = 'docs' AND state <> 'disabled';
```

### Promote the challenger

Run this block instead of the discard block, from the same filled pair. Do not run it after the discard has committed.

Promotion requires an active target, a finished cursor (`backfill_mode` is no longer `cursor`) and no unfinished migration. Queued updates can finish afterwards. Dead jobs on the target produce a warning. `promote()` moves `is_primary` and leaves both columns synced. `search()` follows the flag. Applications that pass their own query vector use `search_with_vector_model()` and name the model until their embedder has switched. Equal dimensions can still be different spaces. These two columns are 384 and 768, so a vector built for one does not match the other.

```sql
SELECT postvec.promote('public.docs', 'body', 'baai-bge-base-en-v1.5');

SELECT pk_value
  FROM postvec.search(
         'public.docs', 'body',
         'revenue and subscription invoices',
         limit_n => 3
       );

SELECT postvec.disable_model(
  'public.docs', 'body',
  'sentence-transformers-all-minilm-l6-v2',
  drop_column => true
);

SELECT model, is_primary, state
  FROM postvec.registry
 WHERE table_name = 'docs' AND state <> 'disabled';
```

The search returns keys 6, 3 and 1, BGE-base's list for that query, where MiniLM returned 6, 3 and 4. The registry query returns one row: `baai-bge-base-en-v1.5`, with `is_primary` true. Open a new session and run the registry query again. It returns that same row.

Disabling the primary while another model is still active raises `promote another model before disabling the primary`. Disabling an entry removes its postvec-owned `postvec_fts_<id>` index. Check that hybrid search still has the full-text index it needs. Run `migrate()` or change the embedding format after one live entry remains.

Leave the session, then remove the container and its anonymous database volume:

```sql
\q
```

```bash
docker rm -f -v postvec-ab
```

## Measured conversion

The six-row demo checks the calls. The scores in this section are a separate corpus measurement.

GTE-large-en-v1.5 was compared with Arctic-embed-l-v2.0 on BEIR test labels and exact cosine search. The converted arm used the production GTE-to-Arctic converter for document vectors and native Arctic for queries. The native arm re-embedded the documents with Arctic. Both Arctic arms used unprefixed query text. The local gRPC route does not apply query templates. Whether SCIDOCS and FiQA belonged to the converter training export was not verified.

Each score triple is nDCG@10, recall@10 and recall@100. The gap is converted Arctic against the measured native Arctic nDCG@10.

| Dataset | GTE | Converted Arctic | Native Arctic | nDCG@10 gap |
| --- | --- | --- | --- | ---: |
| SCIDOCS, native FP32 | 0.2634 / 0.2816 / 0.5862 | 0.1838 / 0.1956 / 0.4288 | 0.1860 / 0.1993 / 0.4272 | -1.18% |
| FiQA, native FP16 | 0.6316 / 0.7266 / 0.9122 | 0.4487 / 0.5140 / 0.7743 | 0.3829 / 0.4442 / 0.7164 | +17.17% |

SCIDOCS scored 1,000 queries and 25,657 documents, all three arms complete, with every document converted and no skips. FiQA scored 648 queries and 57,638 documents, with 57,638 converter responses and no skips. GTE led both fills on both datasets.

GTE's model card reports nDCG@10 of 0.2635 on SCIDOCS and 0.6323 on FiQA. This run measured 0.2634 and 0.6316. Snowflake's card reports 0.2024 and 0.4549, and its reference recipe prefixes queries. This run measured native Arctic at 0.1860 and 0.3829. The FiQA gap of +17.17% uses that measured native score. FP16 and FP32 name the native model precision for that run. The effect of the query prefix and of storing those weights at another precision was not measured. [GTE model card](https://huggingface.co/Alibaba-NLP/gte-large-en-v1.5/blob/64398e609b86432f369a09219c102a3eaa1d3c9e/README.md). [Arctic model card](https://huggingface.co/Snowflake/snowflake-arctic-embed-l-v2.0/blob/ac6544c8a46e00af67e330e85a9028c66b8cfd9a/README.md).

SciFact (native FP32, 300 queries) nDCG@10 was 0.8250 for GTE, 0.6799 for converted Arctic and 0.6948 for native Arctic. NFCorpus (native FP16, 323 queries) was 0.3707, 0.3166 and 0.3328. GTE led both. The Quora runs stopped before scoring: the first while the index was building and the second during conversion. Quora's corpus texts were likely seen in converter training.

## Related

- [Quick start local](/docs/quickstart)
- [How models work](/docs/models/) and [pull](/docs/models/pull)
- [Change the stored model](/docs/guides/migrate)
- [Status](/docs/guides/status) and [retry dead jobs](/docs/guides/retry)
- [SQL reference](/docs/reference/sql)
