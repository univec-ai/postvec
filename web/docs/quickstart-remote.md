---
title: Quick start remote
description: postvec-server and a remote-mode PostgreSQL container on one Docker network. Pick PostgreSQL 16, 17 or 18.
---

# Quick start remote

Two containers on one Docker network:

- PostgreSQL with the postvec extension in [remote mode](/docs/concepts/modes)
- [postvec-server](/docs/server/) for inference, with
  [MiniLM](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2)
  already loaded

SQL is the same as [quick start local](/docs/quickstart). The server
container generates a self-signed certificate at start; the extension
accepts it. The hostname `postvec-server` is both the container name and
a SAN on that certificate.

## 1. Start both containers

<PgSnippet id="docker-quickstart-remote" />

Wait until both are `healthy`. Start the server first: PostgreSQL
reads models at boot, and MiniLM still loading leaves `postvec.models`
empty until the next refresh (`postvec.model_refresh_interval_ms`, 60 s).

<div v-pre>

```bash
docker inspect --format '{{.State.Health.Status}}' postvec-server
docker inspect --format '{{.State.Health.Status}}' postvec
```

</div>

::::: tip Expected
`postvec-server` is `healthy` once MiniLM can answer (`GET /ready`).
`postvec` is `healthy` once PostgreSQL is up and the worker heartbeat
advances. The remote image creates the extension in `POSTGRES_DB` on
first initialization only.
:::::

:::: info Optional
```bash
docker exec postvec-server postvec-server status
docker exec postvec postvec-healthcheck
curl -sk https://127.0.0.1:22222/ready
```

`status` lists the loaded model. `/ready` is `200` once it can serve.
The dashboard is `https://127.0.0.1:22222` (self-signed).
::::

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

## 4. Remove the containers

Exit psql with `\q` and run these commands in the shell.

```bash
docker rm -f -v postvec postvec-server
docker network rm postvec
```

A lasting install uses [Docker](/docs/server/docker) or
[packages](/docs/server/packages) for postvec-server, then
[connect PostgreSQL](/docs/server/connect). RDS, Aurora, Cloud SQL,
Azure, Supabase and Neon use [managed PostgreSQL](/docs/server/managed).

- [Quick start local](/docs/quickstart)
- [SQL functions](/docs/guides/)
- [Dashboard](/docs/server/dashboard)
- [When to use postvec-server](/docs/server/usage)
