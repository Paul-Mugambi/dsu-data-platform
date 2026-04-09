-- ============================================
-- 04: Create Staging Tables
-- Minimal constraints for fast bulk loading
-- ============================================

SET search_path TO pubmed, public;

CREATE TABLE IF NOT EXISTS stg_publications (
    pmid                BIGINT,
    title               TEXT,
    abstract            TEXT,
    doi                 VARCHAR(255),
    pmc_id              VARCHAR(50),
    journal_title       TEXT,
    journal_iso         VARCHAR(255),
    journal_issn        VARCHAR(20),
    volume              VARCHAR(50),
    issue               VARCHAR(50),
    pages               VARCHAR(100),
    pub_date            DATE,
    pub_year            SMALLINT,
    pub_month           SMALLINT,
    pub_day             SMALLINT,
    language            VARCHAR(10),
    country             VARCHAR(100),
    medline_status      VARCHAR(50),
    date_created        DATE,
    date_completed      DATE,
    date_revised        DATE,
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_authors (
    pmid                BIGINT,
    last_name           VARCHAR(255),
    fore_name           VARCHAR(255),
    initials            VARCHAR(20),
    orcid               VARCHAR(50),
    author_order        SMALLINT,
    is_collective       BOOLEAN,
    collective_name     TEXT,
    affiliations        TEXT,           -- semicolon-delimited
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_mesh_terms (
    pmid                BIGINT,
    descriptor_ui       VARCHAR(20),
    descriptor_name     TEXT,
    qualifier_ui        VARCHAR(20),
    qualifier_name      TEXT,
    is_major_topic      BOOLEAN,
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_keywords (
    pmid                BIGINT,
    keyword             TEXT,
    is_major_topic      BOOLEAN,
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_publication_types (
    pmid                BIGINT,
    type_ui             VARCHAR(20),
    type_name           TEXT,
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_grants (
    pmid                BIGINT,
    grant_id            VARCHAR(255),
    acronym             VARCHAR(50),
    agency              TEXT,
    country             VARCHAR(100),
    batch_id            INTEGER
);

CREATE TABLE IF NOT EXISTS stg_references (
    pmid                BIGINT,
    cited_pmid          BIGINT,
    batch_id            INTEGER
);

-- Truncate all staging tables (call before each full load)
CREATE OR REPLACE FUNCTION pubmed.truncate_staging()
RETURNS VOID AS $$
BEGIN
    TRUNCATE stg_publications, stg_authors, stg_mesh_terms,
             stg_keywords, stg_publication_types, stg_grants,
             stg_references;
END;
$$ LANGUAGE plpgsql;
