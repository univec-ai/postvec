---
title: Overview
description: What postvec is, where to start, and the two inference hosts.
---

# Overview

postvec combines full-text (BM25) and semantic search in PostgreSQL. It keeps vectors in sync with your text and lets you compare embedding models on the same queries.

Run inference inside PostgreSQL, on [postvec-server](/docs/server/) or through a [hosted embedding API](/docs/models/providers).

| Starting point | First call |
|---|---|
| A text column with no vectors | [`enable()`](/docs/guides/enable) creates the shadow column and queues existing rows |
| A column that already holds vectors | [`adopt()`](/docs/guides/adopt) registers it and keeps the stored bytes |
| A stored model to replace | [`migrate()`](/docs/guides/migrate) converts vectors in place, or re-embeds them |
| Two models to compare | [A/B testing](/docs/guides/ab-testing) uses `add_model()` to sync a second model, `compare()` to score rankings and `promote()` to change the default |

## Requirements

PostgreSQL 16, 17 or 18. pgvector 0.8 or newer, on the same major.

## Install

| Host | Path |
|---|---|
| Container | [Quick start local](/docs/quickstart) or [both containers](/docs/quickstart-remote) |
| Existing PostgreSQL cluster | [Install packages](/docs/install/packages), then run [postvec setup](/docs/install/setup) |
| RDS, Aurora, Cloud SQL, Azure Flexible Server, Supabase, Neon | [Managed PostgreSQL](/docs/server/managed) |

After setup, [enable a column](/docs/guides/enable), check [embedding progress](/docs/guides/status) and run a [search](/docs/guides/search). For larger tables, [build a vector index](/docs/guides/indexes).

## Inference hosts

| | Embedded (default) | [postvec-server](/docs/server/) |
|---|---|---|
| Runs in | The PostgreSQL launcher, one thread | A separate process, multi-threaded |
| Source text | Stays on the database host, except columns bound to an [external provider](/docs/models/providers) | Reaches the server that holds the model |
| Scale | One host | A CPU or GPU fleet |
| Models | `postvec model ...` on the database host | [Dashboard](/docs/server/dashboard) or HTTP API |
| Managed PostgreSQL | Use postvec-server | [Managed PostgreSQL](/docs/server/managed) |

SQL, the job queue and the sync behaviour are identical in both modes. Use postvec-server for process isolation, more threads on the same VM, a fleet, or a database that cannot load the extension. [When to use postvec-server](/docs/server/usage).

## Other features

| Feature | Guide |
|---|---|
| Recursive chunking for long documents | [Chunking](/docs/guides/chunking) |
| Typed metadata filters | [Filters](/docs/guides/filters) |
| Embedding templates over several columns | [Templates](/docs/guides/templates) |
| Queue status and dead-letter re-drive | [Status](/docs/guides/status), [`retry_dead()`](/docs/guides/retry) |
| Model registry and air-gapped installs | [Models](/docs/models/) |
| An existing pgai or pg_vectorize pipeline | [Coming from pgai](/docs/from-pgai) |

Storage and ANN indexes are pgvector's.

## License

The extension, the CLI and their packages use the PostgreSQL License. `postvec-server` is source-available under the Business Source License 1.1: development, testing, personal production and one 30-day production evaluation per organization are free; organizational production use needs [postvec pro](/server#plans) at €30/month. [License](/docs/license).
