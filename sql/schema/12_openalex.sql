-- ============================================
-- 12: OpenAlex Integration
-- Enriches PubMed data with citation counts,
-- institutional data, topics, and OA status
-- Links via DOI
-- ============================================

SET search_path TO pubmed, public;

-- ── OpenAlex Works ─────────────────────────────────────────────────
-- One row per work matched to a PubMed publication via DOI
CREATE TABLE IF NOT EXISTS openalex_works (
    openalex_id         VARCHAR(50)     PRIMARY KEY,  -- e.g. W2741809807
    pmid                BIGINT,
    doi                 VARCHAR(255),
    title               TEXT,
    
    -- Citation metrics
    cited_by_count      INTEGER         DEFAULT 0,
    cited_by_api_url    TEXT,
    
    -- Publication info
    publication_year    SMALLINT,
    publication_date    DATE,
    source_name         TEXT,           -- journal/venue name
    source_issn         VARCHAR(20),
    source_type         VARCHAR(50),    -- journal, repository, etc.
    source_is_oa        BOOLEAN,
    
    -- Open Access
    is_oa               BOOLEAN         DEFAULT FALSE,
    oa_status           VARCHAR(20),    -- gold, green, hybrid, bronze, closed
    oa_url              TEXT,           -- best OA URL
    
    -- Type and language
    work_type           VARCHAR(50),    -- article, review, book-chapter, etc.
    language            VARCHAR(10),
    
    -- Topics (OpenAlex AI-assigned)
    primary_topic       TEXT,
    primary_subfield    TEXT,
    primary_field       TEXT,
    primary_domain      TEXT,
    
    -- Counts
    authors_count       INTEGER         DEFAULT 0,
    references_count    INTEGER         DEFAULT 0,
    related_works_count INTEGER         DEFAULT 0,
    
    -- Flags
    is_retracted        BOOLEAN         DEFAULT FALSE,
    is_paratext         BOOLEAN         DEFAULT FALSE,
    
    -- Tracking
    fetched_at          TIMESTAMPTZ     DEFAULT NOW(),
    updated_at          TIMESTAMPTZ     DEFAULT NOW()
);

-- ── OpenAlex Authors ───────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_authors (
    id                  BIGSERIAL       PRIMARY KEY,
    openalex_work_id    VARCHAR(50)     NOT NULL REFERENCES openalex_works(openalex_id) ON DELETE CASCADE,
    openalex_author_id  VARCHAR(50),    -- e.g. A5023888391
    author_name         TEXT,
    author_position     VARCHAR(20),    -- first, middle, last
    orcid               VARCHAR(50),
    
    -- Institution
    institution_name    TEXT,
    institution_ror     VARCHAR(50),    -- ROR ID (Research Organization Registry)
    institution_country VARCHAR(10),    -- ISO 2-letter
    institution_type    VARCHAR(50),    -- education, healthcare, company, etc.
    
    raw_affiliation     TEXT
);

-- ── OpenAlex Topics ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_topics (
    id                  BIGSERIAL       PRIMARY KEY,
    openalex_work_id    VARCHAR(50)     NOT NULL REFERENCES openalex_works(openalex_id) ON DELETE CASCADE,
    topic_name          TEXT,
    topic_score         REAL,
    subfield            TEXT,
    field               TEXT,
    domain              TEXT
);

-- ── OpenAlex Referenced Works ──────────────────────────────────────
-- Citation links from OpenAlex (more complete than PubMed)
CREATE TABLE IF NOT EXISTS openalex_references (
    id                  BIGSERIAL       PRIMARY KEY,
    openalex_work_id    VARCHAR(50)     NOT NULL,
    cited_openalex_id   VARCHAR(50)     NOT NULL
);

-- ── OpenAlex Fetch Log ─────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_fetch_log (
    id                  BIGSERIAL       PRIMARY KEY,
    doi                 VARCHAR(255),
    pmid                BIGINT,
    status              VARCHAR(20)     DEFAULT 'pending'
                        CHECK (status IN ('pending','fetched','not_found','failed')),
    openalex_id         VARCHAR(50),
    error_message       TEXT,
    fetched_at          TIMESTAMPTZ     DEFAULT NOW()
);


-- ── Indexes ────────────────────────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_oa_work_pmid ON openalex_works (pmid) WHERE pmid IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_oa_work_doi ON openalex_works (doi) WHERE doi IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_oa_work_cited ON openalex_works (cited_by_count);
CREATE INDEX IF NOT EXISTS idx_oa_work_oa ON openalex_works (oa_status);
CREATE INDEX IF NOT EXISTS idx_oa_work_year ON openalex_works (publication_year);
CREATE INDEX IF NOT EXISTS idx_oa_work_type ON openalex_works (work_type);
CREATE INDEX IF NOT EXISTS idx_oa_auth_work ON openalex_authors (openalex_work_id);
CREATE INDEX IF NOT EXISTS idx_oa_auth_ror ON openalex_authors (institution_ror) WHERE institution_ror IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_oa_auth_country ON openalex_authors (institution_country);
CREATE INDEX IF NOT EXISTS idx_oa_topic_work ON openalex_topics (openalex_work_id);
CREATE INDEX IF NOT EXISTS idx_oa_ref_work ON openalex_references (openalex_work_id);
CREATE INDEX IF NOT EXISTS idx_oa_ref_cited ON openalex_references (cited_openalex_id);
CREATE INDEX IF NOT EXISTS idx_oa_log_doi ON openalex_fetch_log (doi);
CREATE INDEX IF NOT EXISTS idx_oa_log_status ON openalex_fetch_log (status);


-- ============================================
-- VIEWS
-- ============================================

-- ── PubMed + OpenAlex combined view ────────────────────────────────
CREATE OR REPLACE VIEW v_pubmed_openalex AS
SELECT
    p.pmid,
    p.title,
    p.doi,
    p.journal_iso,
    p.pub_year,
    p.language,
    p.medline_status,
    p.pmc_id,
    oa.openalex_id,
    oa.cited_by_count,
    oa.is_oa,
    oa.oa_status,
    oa.oa_url,
    oa.work_type,
    oa.primary_topic,
    oa.primary_field,
    oa.primary_domain,
    oa.is_retracted
FROM publications p
LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
WHERE p.doi IS NOT NULL;


-- ── Citation enrichment view ───────────────────────────────────────
CREATE OR REPLACE VIEW v_citation_enriched AS
SELECT
    p.pmid,
    p.title,
    p.journal_iso,
    p.pub_year,
    COALESCE(oa.cited_by_count, 0) AS openalex_citations,
    COALESCE(internal_cites.count, 0) AS internal_citations,
    CASE
        WHEN COALESCE(oa.cited_by_count, 0) >= 100 THEN 'highly_cited'
        WHEN COALESCE(oa.cited_by_count, 0) >= 20 THEN 'well_cited'
        WHEN COALESCE(oa.cited_by_count, 0) >= 5 THEN 'cited'
        WHEN COALESCE(oa.cited_by_count, 0) >= 1 THEN 'low_cited'
        ELSE 'uncited'
    END AS citation_tier,
    oa.is_oa,
    oa.oa_status
FROM publications p
LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
LEFT JOIN (
    SELECT cited_pmid, COUNT(*) AS count
    FROM article_references GROUP BY cited_pmid
) internal_cites ON internal_cites.cited_pmid = p.pmid;


-- ── Institutional analysis ─────────────────────────────────────────
CREATE OR REPLACE VIEW v_institution_analysis AS
SELECT
    oaa.institution_name,
    oaa.institution_ror,
    oaa.institution_country,
    oaa.institution_type,
    COUNT(DISTINCT oaa.openalex_work_id) AS paper_count,
    COUNT(DISTINCT oaa.openalex_author_id) AS researcher_count,
    ROUND(AVG(oa.cited_by_count)::NUMERIC, 1) AS avg_citations,
    SUM(oa.cited_by_count) AS total_citations,
    COUNT(*) FILTER (WHERE oa.is_oa) AS oa_papers,
    ROUND(100.0 * COUNT(*) FILTER (WHERE oa.is_oa) / NULLIF(COUNT(*), 0), 1) AS oa_rate
FROM openalex_authors oaa
JOIN openalex_works oa ON oa.openalex_id = oaa.openalex_work_id
WHERE oaa.institution_name IS NOT NULL
GROUP BY oaa.institution_name, oaa.institution_ror, oaa.institution_country, oaa.institution_type
HAVING COUNT(DISTINCT oaa.openalex_work_id) >= 2
ORDER BY paper_count DESC;


-- ── Open Access status breakdown ───────────────────────────────────
CREATE OR REPLACE VIEW v_oa_status AS
SELECT
    oa.oa_status,
    COUNT(*) AS paper_count,
    ROUND(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER(), 0), 1) AS percentage,
    ROUND(AVG(oa.cited_by_count)::NUMERIC, 1) AS avg_citations,
    MIN(oa.publication_year) AS first_year,
    MAX(oa.publication_year) AS last_year
FROM openalex_works oa
GROUP BY oa.oa_status
ORDER BY paper_count DESC;


-- ── Topic landscape ────────────────────────────────────────────────
CREATE OR REPLACE VIEW v_topic_landscape AS
SELECT
    ot.domain,
    ot.field,
    ot.subfield,
    ot.topic_name,
    COUNT(DISTINCT ot.openalex_work_id) AS paper_count,
    ROUND(AVG(ot.topic_score)::NUMERIC, 3) AS avg_score,
    ROUND(AVG(oa.cited_by_count)::NUMERIC, 1) AS avg_citations
FROM openalex_topics ot
JOIN openalex_works oa ON oa.openalex_id = ot.openalex_work_id
GROUP BY ot.domain, ot.field, ot.subfield, ot.topic_name
HAVING COUNT(DISTINCT ot.openalex_work_id) >= 2
ORDER BY paper_count DESC;


-- ── OpenAlex enrichment coverage ───────────────────────────────────
CREATE OR REPLACE VIEW v_openalex_coverage AS
SELECT
    p.pub_year,
    COUNT(*) AS total_pubmed,
    COUNT(p.doi) AS has_doi,
    COUNT(oa.openalex_id) AS matched_openalex,
    ROUND(100.0 * COUNT(oa.openalex_id) / NULLIF(COUNT(p.doi), 0), 1) AS match_rate,
    ROUND(AVG(oa.cited_by_count)::NUMERIC, 1) AS avg_citations,
    COUNT(*) FILTER (WHERE oa.is_oa) AS oa_count
FROM publications p
LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
GROUP BY p.pub_year
ORDER BY p.pub_year;


-- ============================================
-- FUNCTIONS
-- ============================================

-- ── Enriched export: PubMed + OpenAlex combined ────────────────────
CREATE OR REPLACE FUNCTION pubmed.export_enriched(
    mesh_filter TEXT DEFAULT NULL,
    year_from SMALLINT DEFAULT NULL,
    year_to SMALLINT DEFAULT NULL,
    min_citations INTEGER DEFAULT 0,
    max_results INTEGER DEFAULT 10000
)
RETURNS TABLE (
    pmid BIGINT, doi VARCHAR, title TEXT, journal VARCHAR, pub_year SMALLINT,
    first_author TEXT, mesh_terms TEXT, openalex_citations INTEGER,
    oa_status VARCHAR, primary_topic TEXT, primary_field TEXT,
    institutions TEXT, countries TEXT, has_full_text BOOLEAN
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid, p.doi, p.title, p.journal_iso, p.pub_year,
        MIN(a.last_name || ', ' || COALESCE(a.fore_name, ''))
            FILTER (WHERE a.author_order = 1) AS first_author,
        STRING_AGG(DISTINCT m.descriptor_name, '; ') AS mesh_terms,
        COALESCE(oa.cited_by_count, 0) AS openalex_citations,
        oa.oa_status,
        oa.primary_topic,
        oa.primary_field,
        STRING_AGG(DISTINCT oaa.institution_name, '; ') AS institutions,
        STRING_AGG(DISTINCT oaa.institution_country, ', ') AS countries,
        (p.pmc_id IS NOT NULL) AS has_full_text
    FROM publications p
    LEFT JOIN authors a ON a.pmid = p.pmid
    LEFT JOIN mesh_terms m ON m.pmid = p.pmid AND m.is_major_topic = TRUE
    LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    LEFT JOIN openalex_authors oaa ON oaa.openalex_work_id = oa.openalex_id
        AND oaa.author_position = 'first'
    WHERE (mesh_filter IS NULL OR EXISTS (
        SELECT 1 FROM mesh_terms mf
        WHERE mf.pmid = p.pmid AND mf.descriptor_name ILIKE mesh_filter
    ))
    AND (year_from IS NULL OR p.pub_year >= year_from)
    AND (year_to IS NULL OR p.pub_year <= year_to)
    AND COALESCE(oa.cited_by_count, 0) >= min_citations
    GROUP BY p.pmid, p.doi, p.title, p.journal_iso, p.pub_year,
             p.pmc_id, oa.cited_by_count, oa.oa_status,
             oa.primary_topic, oa.primary_field
    ORDER BY COALESCE(oa.cited_by_count, 0) DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Updated database overview ──────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.database_overview()
RETURNS TABLE (metric TEXT, value TEXT) AS $$
BEGIN
    RETURN QUERY

    SELECT '── MEDLINE ──'::TEXT, ''::TEXT
    UNION ALL
    SELECT 'Publications', TO_CHAR(COUNT(*), 'FM999,999,999') FROM publications
    UNION ALL
    SELECT 'Authors', TO_CHAR(COUNT(*), 'FM999,999,999') FROM authors
    UNION ALL
    SELECT 'MeSH terms', TO_CHAR(COUNT(*), 'FM999,999,999') FROM mesh_terms
    UNION ALL
    SELECT 'Grants', TO_CHAR(COUNT(*), 'FM999,999,999') FROM grants
    UNION ALL
    SELECT 'Citation links', TO_CHAR(COUNT(*), 'FM999,999,999') FROM article_references

    UNION ALL SELECT '── PMC ──', ''
    UNION ALL
    SELECT 'Papers with PMC ID', TO_CHAR(COUNT(pmc_id), 'FM999,999,999') FROM publications
    UNION ALL
    SELECT 'Full texts downloaded', TO_CHAR(COUNT(*), 'FM999,999,999') FROM full_texts

    UNION ALL SELECT '── BOOKSHELF ──', ''
    UNION ALL
    SELECT 'Books / reports', TO_CHAR(COUNT(*), 'FM999,999') FROM books
    UNION ALL
    SELECT 'Chapters', TO_CHAR(COUNT(*), 'FM999,999') FROM book_chapters

    UNION ALL SELECT '── OPENALEX ──', ''
    UNION ALL
    SELECT 'Works matched', TO_CHAR(COUNT(*), 'FM999,999,999') FROM openalex_works
    UNION ALL
    SELECT 'Avg citations', TO_CHAR(ROUND(AVG(cited_by_count)::NUMERIC, 1), 'FM999,999.0') FROM openalex_works
    UNION ALL
    SELECT 'Open access papers', TO_CHAR(COUNT(*) FILTER (WHERE is_oa), 'FM999,999,999') FROM openalex_works
    UNION ALL
    SELECT 'Institutions tracked', TO_CHAR(COUNT(DISTINCT institution_name), 'FM999,999') FROM openalex_authors WHERE institution_name IS NOT NULL

    UNION ALL SELECT '── MULTILINGUAL ──', ''
    UNION ALL
    SELECT 'MeSH synonyms', TO_CHAR(COUNT(*), 'FM999,999') FROM mesh_synonyms
    UNION ALL
    SELECT 'Languages', TO_CHAR(COUNT(DISTINCT language_code), 'FM999') FROM mesh_synonyms WHERE language_code IS NOT NULL

    UNION ALL SELECT '── COVERAGE ──', ''
    UNION ALL
    SELECT 'Year range', MIN(pub_year)::TEXT || ' – ' || MAX(pub_year)::TEXT FROM publications
    UNION ALL
    SELECT 'Last updated', TO_CHAR(MAX(loaded_at), 'YYYY-MM-DD HH24:MI') FROM publications;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON TABLE openalex_works IS 'OpenAlex work records matched to PubMed via DOI';
COMMENT ON TABLE openalex_authors IS 'Author/institution data from OpenAlex with ROR IDs';
COMMENT ON TABLE openalex_topics IS 'AI-assigned topic classifications from OpenAlex';
COMMENT ON TABLE openalex_references IS 'Citation links from OpenAlex (more complete than PubMed)';
COMMENT ON VIEW v_pubmed_openalex IS 'Combined PubMed + OpenAlex view linked by DOI';
COMMENT ON VIEW v_citation_enriched IS 'Citation tiers using OpenAlex counts';
COMMENT ON VIEW v_institution_analysis IS 'Institutional output and impact analysis';
COMMENT ON VIEW v_oa_status IS 'Open access status breakdown';
COMMENT ON VIEW v_topic_landscape IS 'OpenAlex topic distribution';
COMMENT ON VIEW v_openalex_coverage IS 'OpenAlex match rate by year';
COMMENT ON FUNCTION pubmed.export_enriched IS 'Export PubMed + OpenAlex combined data for CSV/Excel';
