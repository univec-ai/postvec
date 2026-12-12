---
title: A/B test embedding models
description: Compare semantic search results for two models on the same text column, change the default and switch back.
outline: deep
---

# A/B test embedding models

Use `postvec.compare()` to see how two models rank the same documents for the same queries. Each model has its own vector column. The worker keeps both up to date as the text changes. Application searches use the primary model until you change it with `postvec.promote()`.

## Install

A/B testing requires the PostgreSQL extension at version 0.7.0 or later and a synced text column with `chunking => 'none'`. For an existing installation, [upgrade the extension](/docs/install/upgrade) and [load both models](/docs/models/pull). Run the SQL as the table owner with the [required grants](/docs/reference/sql#grants). If you already sync a column, start at [step 3](#_3-add-bge-base) and substitute your table, column and model names.

## Demo

The example compares MiniLM and BGE-base on six documents. It uses Docker and downloads about 437 MB for BGE-base.

### 1. Start PostgreSQL and load both models

<PgSnippet id="docker-ab" />

The image includes MiniLM. The engine retries startup while BGE-base downloads. Activate BGE-base so the engine loads both models on its next attempt.

```bash
docker exec postvec-ab postvec model pull baai-bge-base-en-v1.5 --yes --timeout 20m
docker exec postvec-ab postvec model activate baai-bge-base-en-v1.5 --yes
```

Check the container status. When it returns `healthy`, open psql.

<div v-pre>

```bash
docker inspect --format '{{.State.Health.Status}}' postvec-ab
```

</div>

```bash
docker exec -it postvec-ab psql -U app -d app
```

### 2. Create the sample table

`enable()` creates the MiniLM vector column `body_semantic` and a full-text index. The worker embeds the rows after the insert commits.

```sql
CREATE TABLE docs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  body text
);

SELECT postvec.enable(
  'public.docs', 'body',
  model => 'sentence-transformers-all-minilm-l6-v2',
  create_fts_index => true
);

INSERT INTO docs (body) VALUES
  ('the password reset email arrives within a minute'),
  ('recover an account from the sign-in page'),
  ('quarterly revenue guidance was raised after subscriptions grew'),
  ('the office plants need water twice a week'),
  ('the vector index is rebuilt after a model change'),
  ('subscription invoices go out on the first of the month');
```

### 3. Add BGE-base

Use `fill => 'embed'` to read the source text with BGE-base. The default, `convert`, requires a [converter for the model pair](#convert-existing-vectors). Each additional model uses storage for its vectors and adds work on each edit.

```sql
SELECT postvec.add_model(
  'public.docs', 'body',
  model => 'baai-bge-base-en-v1.5',
  vector_column => 'body_bge',
  fill => 'embed'
);
```

### 4. Check both models

Repeat these queries until both models show zero pending and dead jobs, BGE-base shows `done` and both vector counts reach 6. MiniLM keeps its initial mode, `queue`.

```sql
SELECT s.model, r.is_primary, s.dim, s.backfill_mode,
       s.pending_jobs, s.dead_jobs
  FROM postvec.status() AS s
  JOIN postvec.registry AS r ON r.id = s.registry_id
 WHERE s.relation = 'public.docs' AND s.source_column = 'body'
   AND s.state <> 'disabled'
 ORDER BY r.is_primary DESC;

SELECT count(body_semantic) AS minilm, count(body_bge) AS bge,
       count(body) AS total
  FROM public.docs;
```

`done` means the worker has scanned the table. Queued jobs can still be running. For dead jobs, [fix the cause](/docs/guides/retry) and call `postvec.retry_dead_model('public.docs', 'body', 'baai-bge-base-en-v1.5')` for BGE-base.

### 5. Compare semantic rankings

Model A defaults to the primary, MiniLM. Model B is BGE-base. The query returns the top three document IDs for each model. A warning about an unfinished fill or outstanding jobs means the results can be incomplete.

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

| Query | MiniLM (`pks_a`) | BGE-base (`pks_b`) | Overlap | Rank-biased overlap |
| --- | --- | --- | ---: | ---: |
| 1 | 1, 2, 5 | 1, 2, 5 | 1.0000 | 1.0000 |
| 2 | 6, 3, 4 | 6, 3, 1 | 0.6667 | 0.9004 |

For the second query, the models agree on two of three documents. Rank-biased overlap gives more weight to the first results, where both models put documents 6 and 3 in the same order.

For [hybrid rankings](/docs/guides/search#compare-hybrid-results), run `search_model()` with the same filter and weights for each model.

### 6. Score relevance (optional)

Labels identify the documents that should match each query. Here, grade 2 marks the best match and grade 1 marks another relevant document. The query numbers follow the order in the array.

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

Both models retrieve every relevant document (recall 1.0000). Both score 1.0000 for the first query and 0.8597 for the second on nDCG, which rewards higher grades near the top. Document 3 has the higher grade for query 2, but both models rank it second. The different third results leave these scores tied.

### 7. Change the default and switch back

Promote BGE-base to use it for `search()` and `search_with_vector()`. Both columns stay synced. The search below uses only the semantic ranking so you can check it against query 2.

```sql
SELECT postvec.promote('public.docs', 'body', 'baai-bge-base-en-v1.5');

SELECT pk_value
  FROM postvec.search(
         'public.docs', 'body', 'revenue and subscription invoices',
         semantic_weight => 1, limit_n => 3
       )
 ORDER BY semantic_rank;
```

Expect keys 6, 3 and 1. To switch back to MiniLM, promote it while both models are active.

```sql
SELECT postvec.promote(
  'public.docs', 'body', 'sentence-transformers-all-minilm-l6-v2'
);
```

### 8. Retire the other model

After switching back, remove BGE-base and its vector column. To keep BGE-base instead, leave it primary in step 7 and use `'sentence-transformers-all-minilm-l6-v2'` in the call below.

```sql
SELECT postvec.disable_model(
  'public.docs', 'body', 'baai-bge-base-en-v1.5',
  drop_column => true
);

SELECT model, is_primary
  FROM postvec.registry
 WHERE table_schema = 'public' AND table_name = 'docs'
   AND source_column = 'body' AND state = 'active';
```

The query returns one row with `is_primary = true`. The remaining model keeps the full-text index. Omit `drop_column` to keep the retired vectors. For adopted columns and columns created before 0.7.0, see [column ownership](/docs/reference/sql#column-ownership).

Exit psql with `\q` and remove the demo container and its volume from the shell.

```bash
docker rm -f -v postvec-ab
```

## Use your own data

- Choose representative queries and label documents visible to the role that runs the comparison. See [scoring and labels](/docs/reference/sql#scoring-and-labels).
- `add_model()` copies the primary model's distance, text search configuration, format and trigger mode. On large tables, [index the second vector column](/docs/guides/indexes) before promotion.
- Promotion requires an active model with a completed scan and a settled migration. It warns about pending or dead jobs and a missing vector index when the primary has one. Check coverage before switching.
- If the application supplies query vectors, use `search_with_vector_model()` with the matching model during the switch. Models with equal dimensions can use different vector spaces.
- Return to one active model before changing the format or running [a migration](/docs/guides/migrate).

## Convert existing vectors

If [`postvec.models`](/docs/models/) lists a converter from the primary model to the target, `fill => 'convert'` translates existing vectors. The worker embeds missing rows and later edits from text.

Use a table with a supported model pair. Enter the target model name at the psql prompt.

```sql
\prompt 'Target model: ' target
```

Start the conversion and look up its migration ID.

```sql
SELECT postvec.add_model(
  'public.docs', 'body',
  model => :'target',
  vector_column => 'body_target',
  fill => 'convert'
) AS registry_id \gset

SELECT migration_id, registry_id, state
  FROM postvec.migration_status()
 WHERE registry_id = :registry_id;
```

`add_model()` returns a registry ID. Use the matching `migration_id` for `postvec.migration_abort()` to stop a running or failed conversion and embed the remaining rows from text. After conversion finishes (`done`) or stops (`aborted`), wait for the remaining scan to reach `done`, check both job counts and verify vector coverage as in step 4.

## Measured conversion

This benchmark used exact cosine search and BEIR test labels. It compared GTE-large-en-v1.5 with two sets of Arctic-embed-l-v2.0 document vectors. One set came from the GTE-to-Arctic converter and the other from embedding the documents with Arctic. Both used Arctic for queries with the original query text. Training data overlap with SCIDOCS and FiQA is unknown.

Each score triple is nDCG@10, recall@10 and recall@100. The gap is converted Arctic against the measured native Arctic nDCG@10.

| Dataset | GTE | Converted Arctic | Native Arctic | nDCG@10 gap |
| --- | --- | --- | --- | ---: |
| SCIDOCS, native FP32 | 0.2634 / 0.2816 / 0.5862 | 0.1838 / 0.1956 / 0.4288 | 0.1860 / 0.1993 / 0.4272 | -1.18% |
| FiQA, native FP16 | 0.6316 / 0.7266 / 0.9122 | 0.4487 / 0.5140 / 0.7743 | 0.3829 / 0.4442 / 0.7164 | +17.17% |

The converter processed all 25,657 SCIDOCS documents and 57,638 FiQA documents. GTE ranked highest across 1,000 SCIDOCS queries and 648 FiQA queries.

GTE's model card reports nDCG@10 of 0.2635 on SCIDOCS and 0.6323 on FiQA. This run measured 0.2634 and 0.6316. Snowflake's card reports 0.2024 and 0.4549, and its reference recipe prefixes queries. This run measured native Arctic at 0.1860 and 0.3829. The FiQA gap of +17.17% uses that measured native score. FP16 and FP32 name the native model precision for that run. The comparison uses a single query format and precision per dataset. [GTE model card](https://huggingface.co/Alibaba-NLP/gte-large-en-v1.5/blob/64398e609b86432f369a09219c102a3eaa1d3c9e/README.md). [Arctic model card](https://huggingface.co/Snowflake/snowflake-arctic-embed-l-v2.0/blob/ac6544c8a46e00af67e330e85a9028c66b8cfd9a/README.md).

SciFact (native FP32, 300 queries) nDCG@10 was 0.8250 for GTE, 0.6799 for converted Arctic and 0.6948 for native Arctic. NFCorpus (native FP16, 323 queries) was 0.3707, 0.3166 and 0.3328. GTE led both.

## Related

- [Quick start local](/docs/quickstart)
- [How models work](/docs/models/) and [pull](/docs/models/pull)
- [Change the stored model](/docs/guides/migrate)
- [Status](/docs/guides/status) and [retry dead jobs](/docs/guides/retry)
- [SQL reference](/docs/reference/sql)
