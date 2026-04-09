-- ============================================
-- 07: PMC Full-Text Tables
-- Stores full article text from PubMed Central
-- ============================================

SET search_path TO pubmed, public;

-- ── Full Text Storage ──────────────────────────────────────────────
-- One row per article that has full text in PMC
CREATE TABLE IF NOT EXISTS full_texts (
    pmid                BIGINT          PRIMARY KEY,
    pmc_id              VARCHAR(50)     NOT NULL,
    full_text           TEXT,
    full_text_tsvector  TSVECTOR,
    
    -- Structured sections (parsed from XML)
    section_intro       TEXT,
    section_methods     TEXT,
    section_results     TEXT,
    section_discussion  TEXT,
    section_conclusion  TEXT,
    
    -- Metadata about the full text
    word_count          INTEGER,
    figures_count       INTEGER         DEFAULT 0,
    tables_count        INTEGER         DEFAULT 0,
    references_count    INTEGER         DEFAULT 0,
    supplementary_count INTEGER         DEFAULT 0,
    
    -- Source tracking
    source              VARCHAR(20)     DEFAULT 'pmc_api'
                        CHECK (source IN ('pmc_api', 'pmc_oa_ftp', 'manual')),
    xml_raw             TEXT,           -- original XML for reprocessing
    
    downloaded_at       TIMESTAMPTZ     DEFAULT NOW(),
    parsed_at           TIMESTAMPTZ     DEFAULT NOW()
);

-- ── PMC Download Tracker ───────────────────────────────────────────
-- Track which PMC articles we've attempted to download
CREATE TABLE IF NOT EXISTS pmc_download_log (
    id                  BIGSERIAL       PRIMARY KEY,
    pmid                BIGINT          NOT NULL,
    pmc_id              VARCHAR(50)     NOT NULL,
    status              VARCHAR(20)     DEFAULT 'pending'
                        CHECK (status IN ('pending', 'downloaded', 'parsed', 'failed', 'not_available')),
    error_message       TEXT,
    file_size_bytes     INTEGER,
    attempted_at        TIMESTAMPTZ     DEFAULT NOW()
);

-- ── PMC Open Access File Index ─────────────────────────────────────
-- Tracks which files are available in the PMC OA subset
CREATE TABLE IF NOT EXISTS pmc_oa_index (
    pmc_id              VARCHAR(50)     PRIMARY KEY,
    pmid                BIGINT,
    journal_title       TEXT,
    article_citation    TEXT,
    license             VARCHAR(100),
    license_url         TEXT,
    oa_subset           VARCHAR(50),    -- 'comm' (commercial), 'noncomm', 'other'
    file_path           TEXT,           -- FTP path
    last_updated        DATE,
    indexed_at          TIMESTAMPTZ     DEFAULT NOW()
);


-- ── Auto-update tsvector on full text ──────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.update_fulltext_tsvector()
RETURNS TRIGGER AS $$
BEGIN
    NEW.full_text_tsvector := to_tsvector('english',
        COALESCE(NEW.full_text, '')
    );
    NEW.word_count := array_length(
        string_to_array(COALESCE(NEW.full_text, ''), ' '), 1
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_update_fulltext_tsvector
    BEFORE INSERT OR UPDATE OF full_text
    ON full_texts
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.update_fulltext_tsvector();


-- ── Indexes ────────────────────────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_ft_pmc ON full_texts (pmc_id);
CREATE INDEX IF NOT EXISTS idx_ft_fulltext ON full_texts USING GIN (full_text_tsvector);
CREATE INDEX IF NOT EXISTS idx_ft_wordcount ON full_texts (word_count);
CREATE INDEX IF NOT EXISTS idx_pmc_log_status ON pmc_download_log (status);
CREATE INDEX IF NOT EXISTS idx_pmc_log_pmid ON pmc_download_log (pmid);
CREATE INDEX IF NOT EXISTS idx_pmc_oa_pmid ON pmc_oa_index (pmid);
CREATE INDEX IF NOT EXISTS idx_pmc_oa_license ON pmc_oa_index (oa_subset);


-- ============================================
-- VIEWS
-- ============================================

-- ── Full-text coverage overview ────────────────────────────────────
CREATE OR REPLACE VIEW v_fulltext_coverage AS
SELECT
    p.pub_year,
    COUNT(*) AS total_papers,
    COUNT(p.pmc_id) AS has_pmc_id,
    COUNT(ft.pmid) AS has_full_text,
    ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS pmc_pct,
    ROUND(100.0 * COUNT(ft.pmid) / NULLIF(COUNT(*), 0), 1) AS fulltext_pct
FROM pubmed.publications p
LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
GROUP BY p.pub_year
ORDER BY p.pub_year;


-- ── Download progress dashboard ────────────────────────────────────
CREATE OR REPLACE VIEW v_pmc_download_progress AS
SELECT
    status,
    COUNT(*) AS count,
    ROUND(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER(), 0), 1) AS percentage
FROM pubmed.pmc_download_log
GROUP BY status
ORDER BY count DESC;


-- ── Full-text search across entire papers ──────────────────────────
CREATE OR REPLACE FUNCTION pubmed.search_full_text(
    search_query TEXT,
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    pmid BIGINT,
    pmc_id VARCHAR,
    title TEXT,
    journal_iso VARCHAR,
    pub_year SMALLINT,
    word_count INTEGER,
    relevance REAL,
    snippet TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        ft.pmid,
        ft.pmc_id,
        p.title,
        p.journal_iso,
        p.pub_year,
        ft.word_count,
        ts_rank(ft.full_text_tsvector, websearch_to_tsquery('english', search_query)) AS relevance,
        ts_headline('english', LEFT(ft.full_text, 5000),
            websearch_to_tsquery('english', search_query),
            'MaxWords=50, MinWords=20, StartSel=**, StopSel=**'
        ) AS snippet
    FROM pubmed.full_texts ft
    JOIN pubmed.publications p ON p.pmid = ft.pmid
    WHERE ft.full_text_tsvector @@ websearch_to_tsquery('english', search_query)
    ORDER BY relevance DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Compare abstract vs full-text search ───────────────────────────
-- Useful to show Florence why full text matters
CREATE OR REPLACE FUNCTION pubmed.compare_search(
    search_query TEXT,
    max_results INTEGER DEFAULT 20
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    found_in_abstract BOOLEAN,
    found_in_fulltext BOOLEAN,
    abstract_rank REAL,
    fulltext_rank REAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid,
        p.title,
        (p.abstract_tsvector @@ websearch_to_tsquery('english', search_query)) AS found_in_abstract,
        (ft.full_text_tsvector @@ websearch_to_tsquery('english', search_query)) AS found_in_fulltext,
        COALESCE(ts_rank(p.abstract_tsvector, websearch_to_tsquery('english', search_query)), 0) AS abstract_rank,
        COALESCE(ts_rank(ft.full_text_tsvector, websearch_to_tsquery('english', search_query)), 0) AS fulltext_rank
    FROM pubmed.publications p
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
    WHERE p.abstract_tsvector @@ websearch_to_tsquery('english', search_query)
       OR ft.full_text_tsvector @@ websearch_to_tsquery('english', search_query)
    ORDER BY GREATEST(
        COALESCE(ts_rank(p.abstract_tsvector, websearch_to_tsquery('english', search_query)), 0),
        COALESCE(ts_rank(ft.full_text_tsvector, websearch_to_tsquery('english', search_query)), 0)
    ) DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


COMMENT ON TABLE full_texts IS 'Full article text from PubMed Central (PMC)';
COMMENT ON TABLE pmc_download_log IS 'Track PMC download attempts and status';
COMMENT ON TABLE pmc_oa_index IS 'Index of articles available in the PMC Open Access subset';
COMMENT ON FUNCTION pubmed.search_full_text IS 'Full-text search across entire papers with snippets';
COMMENT ON FUNCTION pubmed.compare_search IS 'Compare abstract-only vs full-text search results';
