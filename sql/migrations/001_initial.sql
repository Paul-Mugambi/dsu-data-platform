-- Migration 001: Initial schema
-- Run all schema scripts in order:
--   01_create_database.sql
--   02_create_tables.sql
--   03_create_indexes.sql
--   04_create_staging.sql
--   05_create_views.sql
--
-- This file is a placeholder for future migrations.
-- Track applied migrations in a migrations table:

SET search_path TO pubmed, public;

CREATE TABLE IF NOT EXISTS schema_migrations (
    version     INTEGER     PRIMARY KEY,
    name        TEXT        NOT NULL,
    applied_at  TIMESTAMPTZ DEFAULT NOW()
);

INSERT INTO schema_migrations (version, name) VALUES (1, 'initial_schema')
ON CONFLICT (version) DO NOTHING;
