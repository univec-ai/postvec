ALTER TABLE postvec.registry
    DROP CONSTRAINT IF EXISTS registry_table_schema_table_name_source_column_key,
    ADD COLUMN IF NOT EXISTS is_primary boolean NOT NULL DEFAULT true;
CREATE UNIQUE INDEX IF NOT EXISTS registry_active_column_model_key
    ON postvec.registry (table_schema, table_name, source_column, model)
    WHERE state <> 'disabled';
CREATE UNIQUE INDEX IF NOT EXISTS registry_primary_entry_key
    ON postvec.registry (table_schema, table_name, source_column)
    WHERE is_primary AND state <> 'disabled';
