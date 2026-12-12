---
layout: page
sidebar: false
title: postvec
titleTemplate: postvec
description: "Fused hybrid search for PostgreSQL: BM25 and semantic search in one SQL call, vectors kept in sync with text and direct conversion between embedding formats. Inference runs locally inside PostgreSQL, on postvec-server or through hosted embedding APIs."
---

<HomePage>
  <template #enable>

```sql
CREATE TABLE docs (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  body     text,
  category text
);

SELECT postvec.enable(
  'public.docs', 'body',
  model            => 'sentence-transformers-all-minilm-l6-v2',
  create_fts_index => true
);

INSERT INTO docs (body, category) VALUES
  ('How to change embedding models', 'engineering'),
  ('Quarterly revenue forecast', 'finance');

SELECT count(body_semantic) AS filled FROM docs;
```

  </template>
  <template #search>

```sql
SELECT d.id, d.body, s.rrf_score
  FROM postvec.search(
         'public.docs', 'body',
         'embedding models',
         filter => '{"category": "engineering"}'::jsonb
       ) AS s
  JOIN public.docs AS d
    ON d.id = s.pk_value::bigint
 ORDER BY s.rrf_score DESC;
```

  </template>
  <template #adopt>

```sql
SELECT postvec.adopt(
  'public.legacy', 'body',
  vector_column => 'embedding',
  model         => 'openai-text-embedding-ada-002',
  backfill      => 'none'
);
```

  </template>
  <template #migrate>

```sql
SELECT postvec.migrate(
  'public.docs', 'body',
  new_model => 'baai-bge-m3'
) AS migration_id \gset

SELECT state, rows_done, rows_total, progress_pct
  FROM postvec.migration_status(:migration_id);
```

  </template>
  <template #ab>

```sql
SELECT query_index,
       round(overlap_at_k::numeric, 4) AS overlap,
       round(rbo_at_k::numeric, 4) AS rbo,
       pks_a, pks_b
  FROM postvec.compare(
         'public.docs', 'body',
         ARRAY['reset a forgotten password'],
         model_b => 'baai-bge-base-en-v1.5',
         limit_n => 3
       );
```

  </template>
</HomePage>
