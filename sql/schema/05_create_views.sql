-- ============================================
-- 05: Create Views
-- Useful queries for bibliometric analysis
-- ============================================

SET search_path TO pubmed, public;

-- ── Full article view with author count ────────────────────────────
CREATE OR REPLACE VIEW v_articles AS
SELECT
    p.pmid,
    p.title,
    p.doi,
    p.journal_title,
    p.journal_iso,
    p.pub_date,
    p.pub_year,
    p.language,
    p.abstract,
    COUNT(DISTINCT a.id) AS author_count,
    COUNT(DISTINCT m.id) AS mesh_count,
    COUNT(DISTINCT k.id) AS keyword_count
FROM publications p
LEFT JOIN authors a ON a.pmid = p.pmid
LEFT JOIN mesh_terms m ON m.pmid = p.pmid
LEFT JOIN keywords k ON k.pmid = p.pmid
GROUP BY p.pmid, p.title, p.doi, p.journal_title, p.journal_iso,
         p.pub_date, p.pub_year, p.language, p.abstract;


-- ── Publications per year ──────────────────────────────────────────
CREATE OR REPLACE VIEW v_publications_by_year AS
SELECT
    pub_year,
    COUNT(*) AS article_count,
    COUNT(DISTINCT journal_iso) AS journal_count,
    COUNT(*) FILTER (WHERE language = 'eng') AS english_count
FROM publications
GROUP BY pub_year
ORDER BY pub_year;


-- ── Top journals ───────────────────────────────────────────────────
CREATE OR REPLACE VIEW v_top_journals AS
SELECT
    journal_iso,
    journal_title,
    COUNT(*) AS article_count,
    MIN(pub_year) AS first_year,
    MAX(pub_year) AS last_year
FROM publications
WHERE journal_iso IS NOT NULL
GROUP BY journal_iso, journal_title
ORDER BY article_count DESC;


-- ── Top MeSH terms ─────────────────────────────────────────────────
CREATE OR REPLACE VIEW v_top_mesh AS
SELECT
    descriptor_ui,
    descriptor_name,
    COUNT(*) AS usage_count,
    COUNT(*) FILTER (WHERE is_major_topic) AS major_topic_count
FROM mesh_terms
GROUP BY descriptor_ui, descriptor_name
ORDER BY usage_count DESC;


-- ── Author collaboration (authors per paper distribution) ──────────
CREATE OR REPLACE VIEW v_author_distribution AS
SELECT
    author_count,
    COUNT(*) AS paper_count
FROM (
    SELECT pmid, COUNT(*) AS author_count
    FROM authors
    GROUP BY pmid
) sub
GROUP BY author_count
ORDER BY author_count;


-- ── Publication type breakdown ─────────────────────────────────────
CREATE OR REPLACE VIEW v_publication_type_summary AS
SELECT
    type_name,
    COUNT(*) AS article_count,
    MIN(p.pub_year) AS first_year,
    MAX(p.pub_year) AS last_year
FROM publication_types pt
JOIN publications p ON p.pmid = pt.pmid AND p.pub_year = p.pub_year
GROUP BY type_name
ORDER BY article_count DESC;


-- ── Pipeline status dashboard ──────────────────────────────────────
CREATE OR REPLACE VIEW v_pipeline_status AS
SELECT
    j.job_id,
    j.query_string,
    j.date_from,
    j.date_to,
    j.status AS job_status,
    j.total_count,
    j.records_fetched,
    COUNT(b.batch_id) AS total_batches,
    COUNT(b.batch_id) FILTER (WHERE b.status = 'loaded') AS loaded_batches,
    SUM(b.records_loaded) AS total_loaded,
    j.started_at,
    j.completed_at
FROM harvest_jobs j
LEFT JOIN load_batches b ON b.job_id = j.job_id
GROUP BY j.job_id
ORDER BY j.created_at DESC;


-- ── Full-text search helper function ───────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.search_articles(
    search_query TEXT,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    journal_iso VARCHAR,
    pub_year SMALLINT,
    relevance REAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid,
        p.title,
        p.journal_iso,
        p.pub_year,
        ts_rank(p.abstract_tsvector, websearch_to_tsquery('english', search_query)) AS relevance
    FROM publications p
    WHERE p.abstract_tsvector @@ websearch_to_tsquery('english', search_query)
    ORDER BY relevance DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;
