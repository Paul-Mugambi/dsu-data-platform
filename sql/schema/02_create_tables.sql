-- ============================================
-- 02: Create Production Tables
-- Normalized schema with year-based partitioning
-- ============================================

SET search_path TO pubmed, public;

-- ── Publications (core table, partitioned by year) ─────────────────
CREATE TABLE IF NOT EXISTS publications (
    pmid                BIGINT          NOT NULL,
    title               TEXT,
    abstract            TEXT,
    abstract_tsvector   TSVECTOR,       -- full-text search
    doi                 VARCHAR(255),
    pmc_id              VARCHAR(50),
    journal_title       TEXT,
    journal_iso         VARCHAR(255),
    journal_issn        VARCHAR(20),
    volume              VARCHAR(50),
    issue               VARCHAR(50),
    pages               VARCHAR(100),
    pub_date            DATE,
    pub_year            SMALLINT        NOT NULL,
    pub_month           SMALLINT,
    pub_day             SMALLINT,
    pub_type_list       TEXT[],         -- array of publication types
    language            VARCHAR(10)     DEFAULT 'eng',
    country             VARCHAR(100),
    medline_status      VARCHAR(50),
    date_created        DATE,
    date_completed      DATE,
    date_revised        DATE,
    loaded_at           TIMESTAMPTZ     DEFAULT NOW(),
    updated_at          TIMESTAMPTZ     DEFAULT NOW(),
    PRIMARY KEY (pmid, pub_year)
) PARTITION BY RANGE (pub_year);

-- Create partitions (adjust range as needed for your dataset)
CREATE TABLE IF NOT EXISTS publications_pre2000
    PARTITION OF publications FOR VALUES FROM (MINVALUE) TO (2000);

CREATE TABLE IF NOT EXISTS publications_2000_2004
    PARTITION OF publications FOR VALUES FROM (2000) TO (2005);

CREATE TABLE IF NOT EXISTS publications_2005_2009
    PARTITION OF publications FOR VALUES FROM (2005) TO (2010);

CREATE TABLE IF NOT EXISTS publications_2010_2014
    PARTITION OF publications FOR VALUES FROM (2010) TO (2015);

CREATE TABLE IF NOT EXISTS publications_2015_2019
    PARTITION OF publications FOR VALUES FROM (2015) TO (2020);

CREATE TABLE IF NOT EXISTS publications_2020_2024
    PARTITION OF publications FOR VALUES FROM (2020) TO (2025);

CREATE TABLE IF NOT EXISTS publications_2025_plus
    PARTITION OF publications FOR VALUES FROM (2025) TO (MAXVALUE);

-- Auto-update tsvector on insert/update
CREATE OR REPLACE FUNCTION pubmed.update_tsvector()
RETURNS TRIGGER AS $$
BEGIN
    NEW.abstract_tsvector := to_tsvector('english',
        COALESCE(NEW.title, '') || ' ' || COALESCE(NEW.abstract, '')
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_update_tsvector
    BEFORE INSERT OR UPDATE OF title, abstract
    ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.update_tsvector();


-- ── Authors ────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS authors (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    last_name           VARCHAR(255),
    fore_name           VARCHAR(255),
    initials            VARCHAR(20),
    orcid               VARCHAR(50),
    author_order        SMALLINT        NOT NULL,
    is_collective       BOOLEAN         DEFAULT FALSE,
    collective_name     TEXT
);


-- ── Author Affiliations ───────────────────────────────────────────
CREATE TABLE IF NOT EXISTS author_affiliations (
    id                  BIGSERIAL       PRIMARY KEY,
    author_id           BIGINT          NOT NULL REFERENCES authors(id) ON DELETE CASCADE,
    affiliation         TEXT            NOT NULL
);


-- ── MeSH Terms ─────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS mesh_terms (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    descriptor_ui       VARCHAR(20),
    descriptor_name     TEXT            NOT NULL,
    qualifier_ui        VARCHAR(20),
    qualifier_name      TEXT,
    is_major_topic      BOOLEAN         DEFAULT FALSE
);


-- ── Keywords ───────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS keywords (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    keyword             TEXT            NOT NULL,
    is_major_topic      BOOLEAN         DEFAULT FALSE
);


-- ── Publication Types ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS publication_types (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    type_ui             VARCHAR(20),
    type_name           TEXT            NOT NULL
);


-- ── Grants ─────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS grants (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    grant_id            VARCHAR(255),
    acronym             VARCHAR(50),
    agency              TEXT,
    country             VARCHAR(100)
);


-- ── References (article → cited PMIDs) ─────────────────────────────
CREATE TABLE IF NOT EXISTS article_references (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    cited_pmid          BIGINT          NOT NULL
);


-- ── Job Tracking ───────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS harvest_jobs (
    job_id              SERIAL          PRIMARY KEY,
    query_string        TEXT            NOT NULL,
    date_from           DATE,
    date_to             DATE,
    status              VARCHAR(20)     DEFAULT 'pending'
                        CHECK (status IN ('pending','running','completed','failed')),
    total_count         INTEGER,
    records_fetched     INTEGER         DEFAULT 0,
    error_message       TEXT,
    started_at          TIMESTAMPTZ,
    completed_at        TIMESTAMPTZ,
    created_at          TIMESTAMPTZ     DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS load_batches (
    batch_id            SERIAL          PRIMARY KEY,
    job_id              INTEGER         REFERENCES harvest_jobs(job_id),
    batch_file          TEXT,
    status              VARCHAR(20)     DEFAULT 'pending'
                        CHECK (status IN ('pending','staging','staged','loading','loaded','failed')),
    records_staged      INTEGER         DEFAULT 0,
    records_loaded      INTEGER         DEFAULT 0,
    error_message       TEXT,
    started_at          TIMESTAMPTZ,
    completed_at        TIMESTAMPTZ,
    created_at          TIMESTAMPTZ     DEFAULT NOW()
);


COMMENT ON TABLE publications IS 'Core PubMed article metadata, partitioned by pub_year';
COMMENT ON TABLE authors IS 'Article authors with ordering';
COMMENT ON TABLE mesh_terms IS 'MeSH descriptors and qualifiers per article';
COMMENT ON TABLE keywords IS 'Author-assigned keywords';
COMMENT ON TABLE publication_types IS 'Publication type classification';
COMMENT ON TABLE grants IS 'Funding/grant information';
COMMENT ON TABLE article_references IS 'Citation links between articles';
COMMENT ON TABLE harvest_jobs IS 'ETL job tracking — harvest stage';
COMMENT ON TABLE load_batches IS 'ETL job tracking — load stage';
