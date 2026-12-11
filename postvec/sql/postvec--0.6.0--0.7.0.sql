-- postvec 0.6.0 -> 0.7.0. Applied by ALTER EXTENSION postvec UPDATE.
SELECT pg_advisory_xact_lock(hashtext('postvec_schema'));

ALTER TABLE postvec.registry
    DROP CONSTRAINT registry_table_schema_table_name_source_column_key,
    ADD COLUMN is_primary boolean NOT NULL DEFAULT true;
CREATE UNIQUE INDEX registry_active_column_model_key
    ON postvec.registry (table_schema, table_name, source_column, model)
    WHERE state <> 'disabled';
CREATE UNIQUE INDEX registry_primary_entry_key
    ON postvec.registry (table_schema, table_name, source_column)
    WHERE is_primary AND state <> 'disabled';

CREATE FUNCTION postvec."add_model"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT,
    "vector_column" TEXT,
    "fill" TEXT DEFAULT 'convert',
    "index_mode" TEXT DEFAULT 'manual'
) RETURNS bigint
STRICT
LANGUAGE c
AS 'MODULE_PATHNAME', 'add_model_wrapper';

CREATE FUNCTION postvec."promote"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT
) RETURNS void
STRICT
LANGUAGE c
AS 'MODULE_PATHNAME', 'promote_wrapper';

CREATE FUNCTION postvec."compare"(
    "relation" TEXT,
    "column_name" TEXT,
    "queries" TEXT[],
    "model_b" TEXT,
    "model_a" TEXT DEFAULT NULL,
    "limit_n" INT DEFAULT 10,
    "filter" jsonb DEFAULT NULL,
    "labels" regclass DEFAULT NULL
) RETURNS TABLE (
    "query_index" INT,
    "query" TEXT,
    "overlap_at_k" double precision,
    "pks_a" TEXT[],
    "pks_b" TEXT[],
    "rbo_at_k" double precision,
    "recall_at_k_a" double precision,
    "recall_at_k_b" double precision,
    "ndcg_at_k_a" double precision,
    "ndcg_at_k_b" double precision
)
LANGUAGE c
AS 'MODULE_PATHNAME', 'compare_wrapper';

CREATE FUNCTION postvec."search_model"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT,
    "query" TEXT,
    "limit_n" INT DEFAULT 10,
    "semantic_weight" real DEFAULT 0.5,
    "rrf_k" INT DEFAULT 60,
    "candidates" INT DEFAULT NULL,
    "filter" jsonb DEFAULT NULL
) RETURNS TABLE (
    "pk_value" TEXT,
    "rrf_score" double precision,
    "semantic_rank" bigint,
    "fts_rank" bigint,
    "semantic_distance" double precision,
    "fts_score" double precision,
    "chunk_seq" INT,
    "chunk_start" bigint,
    "chunk_end" bigint,
    "chunk_text" TEXT
)
LANGUAGE c
AS 'MODULE_PATHNAME', 'search_model_wrapper';

CREATE FUNCTION postvec."search_with_vector_model"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT,
    "query_vector" real[],
    "query_text" TEXT DEFAULT '',
    "limit_n" INT DEFAULT 10,
    "semantic_weight" real DEFAULT 0.5,
    "rrf_k" INT DEFAULT 60,
    "candidates" INT DEFAULT NULL,
    "filter" jsonb DEFAULT NULL
) RETURNS TABLE (
    "pk_value" TEXT,
    "rrf_score" double precision,
    "semantic_rank" bigint,
    "fts_rank" bigint,
    "semantic_distance" double precision,
    "fts_score" double precision,
    "chunk_seq" INT,
    "chunk_start" bigint,
    "chunk_end" bigint,
    "chunk_text" TEXT
)
LANGUAGE c
AS 'MODULE_PATHNAME', 'search_with_vector_model_wrapper';

CREATE FUNCTION postvec."disable_model"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT,
    "drop_column" bool DEFAULT false,
    "drop_destination" bool DEFAULT false
) RETURNS void
STRICT
LANGUAGE c
AS 'MODULE_PATHNAME', 'disable_model_wrapper';

CREATE FUNCTION postvec."create_vector_index_model"(
    "relation" TEXT,
    "column_name" TEXT,
    "model" TEXT
) RETURNS void
STRICT
LANGUAGE c
AS 'MODULE_PATHNAME', 'create_vector_index_model_wrapper';

CREATE FUNCTION postvec."retry_dead_model"(
    "relation" regclass,
    "column_name" TEXT,
    "model" TEXT,
    "dead_ids" bigint[] DEFAULT NULL
) RETURNS bigint
SECURITY DEFINER
SET search_path TO pg_catalog, pg_temp
LANGUAGE c
AS 'MODULE_PATHNAME', 'retry_dead_model_wrapper';

ALTER FUNCTION postvec.search_model(text, text, text, text, integer, real, integer, integer, jsonb)
    SET hnsw.iterative_scan = 'relaxed_order';
ALTER FUNCTION postvec.search_with_vector_model(text, text, text, real[], text, integer, real, integer, integer, jsonb)
    SET hnsw.iterative_scan = 'relaxed_order';
ALTER FUNCTION postvec.compare(text, text, text[], text, text, integer, jsonb, regclass)
    SET hnsw.iterative_scan = 'relaxed_order';
REVOKE EXECUTE ON FUNCTION postvec.compare(text, text, text[], text, text, integer, jsonb, regclass) FROM PUBLIC;

CREATE OR REPLACE FUNCTION postvec.refresh_lexical_stats(relation regclass, column_name text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
DECLARE rid bigint; err text;
BEGIN
    IF NOT pg_has_role(postvec._invoker(), (SELECT relowner FROM pg_class WHERE oid = relation), 'USAGE') THEN
        RAISE EXCEPTION 'postvec: must own % to refresh its lexical stats', relation
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    FOR rid IN
        SELECT r.id FROM postvec.registry r
        JOIN pg_class c ON c.oid = relation
        JOIN pg_namespace ns ON ns.oid = c.relnamespace
        WHERE r.table_schema = ns.nspname AND r.table_name = c.relname
          AND r.source_column = column_name AND r.state <> 'disabled'
        ORDER BY r.id
    LOOP
        err := postvec._refresh_lexical_stats(rid);
        IF err IS NOT NULL THEN RAISE EXCEPTION 'postvec: lexical stats refresh failed: %', err; END IF;
    END LOOP;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'postvec: %.% is not enabled', relation, column_name;
    END IF;
END $$;

-- Releases up to 0.6.0 read cursor-fill chunks in the key's text order, so an
-- unfinished column-mode fill on an integer, numeric or date key may have
-- passed rows it never queued. Restart the walk of synced fills only: rows
-- that already have a vector are filtered, so only the fill the operator
-- asked for runs. Observed entries, entries with dead-lettered jobs (a walk
-- would retry them without retry_dead()), finished fills and chunked entries
-- are left to the documented manual repair.
UPDATE postvec.registry r
   SET backfill_watermark = NULL
 WHERE r.backfill_mode = 'cursor' AND r.chunking = 'none' AND r.trigger_mode <> 'none'
   AND r.backfill_watermark IS NOT NULL
   AND NOT EXISTS (SELECT FROM postvec.jobs_dead d WHERE d.registry_id = r.id);
