---
title: Quick start local
description: Hybrid search in one postvec container. Pick PostgreSQL 16, 17 or 18.
---

# Quick start local

Run hybrid search in a PostgreSQL container with the bundled [MiniLM](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2) model. For inference on a separate server, use [quick start remote](/docs/quickstart-remote).

## 1. Run the local image

<PgSnippet id="docker-quickstart" />

Wait until status is `healthy` (PostgreSQL is up and MiniLM is loaded):

<div v-pre>

```bash
docker inspect --format '{{.State.Health.Status}}' postvec
```

</div>

## 2. Enable a column and insert

```bash
docker exec -i postvec psql -U app -d app <<'SQL'
CREATE TABLE docs (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  body text,
  category text
);

SELECT postvec.enable(
  'public.docs', 'body',
  model => 'sentence-transformers-all-minilm-l6-v2',
  create_fts_index => true
);

INSERT INTO docs (body, category) VALUES
  ('quarterly revenue guidance was raised after strong subscription growth',
   'finance'),
  ('migrating embedding models normally requires re-embedding source text',
   'engineering'),
  ('the office plants need watering twice a week',
   'office');
SQL
```

Open psql to check the worker and run the search.

```bash
docker exec -it postvec psql -U app -d app
```

The worker fills the vectors after the insert commits. Repeat both queries until all three rows have vectors and both job counts are zero.

```sql
SELECT relation, pending_jobs, dead_jobs FROM postvec.status();

SELECT count(*) FILTER (WHERE body_semantic IS NOT NULL) AS filled,
       count(*) AS total
  FROM docs;
```

## 3. Index and search

Create a vector index for the column.

```sql
SELECT postvec.create_vector_index('public.docs', 'body');
```

Rank the documents by their combined semantic and full-text scores.

```sql
SELECT d.id, d.body,
       round(s.rrf_score::numeric, 5) AS score,
       s.semantic_rank, s.fts_rank
  FROM postvec.search(
         'public.docs', 'body',
         'embedding model migration'
       ) AS s
  JOIN public.docs AS d ON d.id = s.pk_value::bigint
 ORDER BY s.rrf_score DESC;
```

:::: tip Expected
The engineering document (id 2) ranks first in both semantic and full-text search. The worker reports `has_vector_index = true` in `postvec.status()`.
::::

## 4. Remove the container

Exit psql with `\q`, then remove the container and its volume.

```bash
docker rm -f -v postvec
```

An existing cluster uses [packages](/docs/install/packages) then
[configure](/docs/install/setup). RDS, Aurora, Cloud SQL, Azure,
Supabase and Neon use [managed PostgreSQL](/docs/server/managed).

- [A/B test a second model](/docs/guides/ab-testing)
- [SQL functions](/docs/guides/)
- [BM25](/docs/guides/bm25)
- [Eventual consistency](/docs/concepts/consistency)
- [postvec-server](/docs/server/)
