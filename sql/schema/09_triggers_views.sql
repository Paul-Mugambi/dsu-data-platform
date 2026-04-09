-- ============================================
-- 09: Triggers & Ready Views
-- Auto-maintenance + pre-built analysis views
-- ============================================

SET search_path TO pubmed, public;


-- ============================================
-- TRIGGERS
-- ============================================

-- ── 1. Auto-update timestamps on any record change ─────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_publications_updated
    BEFORE UPDATE ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_set_updated_at();


-- ── 2. Auto-set pub_year from pub_date if missing ──────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_auto_pub_year()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.pub_year IS NULL AND NEW.pub_date IS NOT NULL THEN
        NEW.pub_year := EXTRACT(YEAR FROM NEW.pub_date);
    END IF;
    -- Default to 1900 if still null (partition requires it)
    IF NEW.pub_year IS NULL THEN
        NEW.pub_year := 1900;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_auto_pub_year
    BEFORE INSERT OR UPDATE ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_auto_pub_year();


-- ── 3. Auto-normalize DOI (lowercase, strip whitespace) ────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_doi()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.doi IS NOT NULL THEN
        NEW.doi := LOWER(TRIM(NEW.doi));
        -- Remove common URL prefixes
        NEW.doi := REPLACE(NEW.doi, 'https://doi.org/', '');
        NEW.doi := REPLACE(NEW.doi, 'http://doi.org/', '');
        NEW.doi := REPLACE(NEW.doi, 'doi:', '');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_doi
    BEFORE INSERT OR UPDATE OF doi ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_doi();


-- ── 4. Auto-normalize PMC ID format ────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_pmc_id()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.pmc_id IS NOT NULL THEN
        NEW.pmc_id := UPPER(TRIM(NEW.pmc_id));
        -- Ensure PMC prefix
        IF NEW.pmc_id NOT LIKE 'PMC%' THEN
            NEW.pmc_id := 'PMC' || NEW.pmc_id;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_pmc_id
    BEFORE INSERT OR UPDATE OF pmc_id ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_pmc_id();


-- ── 5. Auto-normalize language code ────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_language()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.language IS NOT NULL THEN
        NEW.language := LOWER(TRIM(NEW.language));
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_language
    BEFORE INSERT OR UPDATE OF language ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_language();


-- ── 6. Auto-normalize ORCID format ─────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_orcid()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.orcid IS NOT NULL THEN
        NEW.orcid := TRIM(NEW.orcid);
        NEW.orcid := REPLACE(NEW.orcid, 'https://orcid.org/', '');
        NEW.orcid := REPLACE(NEW.orcid, 'http://orcid.org/', '');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_orcid
    BEFORE INSERT OR UPDATE OF orcid ON authors
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_orcid();


-- ── 7. Auto-normalize MeSH synonym on insert ──────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_synonym()
RETURNS TRIGGER AS $$
BEGIN
    NEW.synonym_normalized := LOWER(unaccent(TRIM(NEW.synonym)));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_synonym
    BEFORE INSERT OR UPDATE ON mesh_synonyms
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_synonym();


-- ── 8. Auto-normalize MeSH translation on insert ──────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_translation()
RETURNS TRIGGER AS $$
BEGIN
    NEW.translated_norm := LOWER(unaccent(TRIM(NEW.translated_name)));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_translation
    BEFORE INSERT OR UPDATE ON mesh_translations
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_translation();


-- ── 9. Auto-log data changes for audit trail ───────────────────────
CREATE TABLE IF NOT EXISTS pubmed.audit_log (
    id              BIGSERIAL       PRIMARY KEY,
    table_name      TEXT            NOT NULL,
    operation       VARCHAR(10)     NOT NULL,  -- INSERT, UPDATE, DELETE
    record_id       TEXT,
    changed_at      TIMESTAMPTZ     DEFAULT NOW(),
    changed_by      TEXT            DEFAULT current_user,
    old_values      JSONB,
    new_values      JSONB
);

CREATE INDEX IF NOT EXISTS idx_audit_table ON pubmed.audit_log (table_name);
CREATE INDEX IF NOT EXISTS idx_audit_time ON pubmed.audit_log (changed_at);

CREATE OR REPLACE FUNCTION pubmed.trg_audit_publications()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, old_values)
        VALUES ('publications', 'DELETE', OLD.pmid::TEXT,
            jsonb_build_object('pmid', OLD.pmid, 'title', OLD.title, 'doi', OLD.doi));
        RETURN OLD;
    ELSIF TG_OP = 'UPDATE' THEN
        -- Only log if meaningful fields changed
        IF OLD.title != NEW.title OR OLD.abstract != NEW.abstract
            OR OLD.doi IS DISTINCT FROM NEW.doi
            OR OLD.medline_status IS DISTINCT FROM NEW.medline_status THEN
            INSERT INTO pubmed.audit_log (table_name, operation, record_id, old_values, new_values)
            VALUES ('publications', 'UPDATE', NEW.pmid::TEXT,
                jsonb_build_object('title', OLD.title, 'doi', OLD.doi, 'medline_status', OLD.medline_status),
                jsonb_build_object('title', NEW.title, 'doi', NEW.doi, 'medline_status', NEW.medline_status));
        END IF;
        RETURN NEW;
    ELSIF TG_OP = 'INSERT' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, new_values)
        VALUES ('publications', 'INSERT', NEW.pmid::TEXT,
            jsonb_build_object('pmid', NEW.pmid, 'title', LEFT(NEW.title, 200)));
        RETURN NEW;
    END IF;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_audit_publications
    AFTER INSERT OR UPDATE OR DELETE ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_audit_publications();


-- ── 10. Auto-update language stats when synonyms change ────────────
CREATE OR REPLACE FUNCTION pubmed.trg_update_language_stats()
RETURNS TRIGGER AS $$
BEGIN
    UPDATE pubmed.mesh_languages l
    SET total_terms = sub.cnt
    FROM (
        SELECT language_code, COUNT(*) AS cnt
        FROM pubmed.mesh_synonyms
        WHERE language_code IS NOT NULL
        GROUP BY language_code
    ) sub
    WHERE l.language_code = sub.language_code;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_update_lang_stats
    AFTER INSERT OR DELETE ON mesh_synonyms
    FOR EACH STATEMENT
    EXECUTE FUNCTION pubmed.trg_update_language_stats();


-- ── 11. Prevent duplicate PMIDs in staging ─────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_warn_duplicate_staging()
RETURNS TRIGGER AS $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pubmed.stg_publications
        WHERE pmid = NEW.pmid AND batch_id = NEW.batch_id
    ) THEN
        RAISE NOTICE 'Duplicate PMID % in batch %, skipping', NEW.pmid, NEW.batch_id;
        RETURN NULL;  -- skip the insert
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_dedup_staging
    BEFORE INSERT ON stg_publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_warn_duplicate_staging();


-- ============================================
-- READY VIEWS — Pre-built for analysis
-- ============================================

-- ── V1: Executive Dashboard ────────────────────────────────────────
-- One view, all key metrics
CREATE OR REPLACE VIEW v_dashboard AS
SELECT
    (SELECT COUNT(*) FROM publications) AS total_publications,
    (SELECT COUNT(*) FROM authors) AS total_authors,
    (SELECT COUNT(DISTINCT descriptor_ui) FROM mesh_terms) AS unique_mesh_terms,
    (SELECT COUNT(*) FROM grants) AS total_grants,
    (SELECT COUNT(*) FROM article_references) AS total_citations,
    (SELECT COUNT(pmc_id) FROM publications WHERE pmc_id IS NOT NULL) AS papers_with_pmc,
    (SELECT COUNT(*) FROM full_texts) AS full_texts_downloaded,
    (SELECT COUNT(*) FROM mesh_synonyms) AS mesh_synonyms_loaded,
    (SELECT COUNT(DISTINCT language_code) FROM mesh_synonyms WHERE language_code IS NOT NULL) AS languages_supported,
    (SELECT MIN(pub_year) FROM publications) AS earliest_year,
    (SELECT MAX(pub_year) FROM publications) AS latest_year;


-- ── V2: Publication Trends by Year ─────────────────────────────────
CREATE OR REPLACE VIEW v_yearly_trends AS
SELECT
    p.pub_year,
    COUNT(*) AS total_papers,
    COUNT(DISTINCT a.id) FILTER (WHERE a.author_order = 1) AS unique_first_authors,
    COUNT(DISTINCT p.journal_iso) AS unique_journals,
    COUNT(p.pmc_id) AS open_access_pmc,
    ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS oa_percentage,
    COUNT(*) FILTER (WHERE p.language = 'eng') AS english_papers,
    COUNT(*) FILTER (WHERE p.language != 'eng') AS non_english_papers,
    ROUND(AVG(auth_counts.author_count), 1) AS avg_authors_per_paper
FROM publications p
LEFT JOIN authors a ON a.pmid = p.pmid
LEFT JOIN (
    SELECT pmid, COUNT(*) AS author_count FROM authors GROUP BY pmid
) auth_counts ON auth_counts.pmid = p.pmid
GROUP BY p.pub_year
ORDER BY p.pub_year;


-- ── V3: Journal Rankings ───────────────────────────────────────────
CREATE OR REPLACE VIEW v_journal_rankings AS
SELECT
    p.journal_iso,
    p.journal_title,
    COUNT(*) AS article_count,
    COUNT(DISTINCT CONCAT(a.last_name, a.fore_name)) AS unique_authors,
    MIN(p.pub_year) AS first_year,
    MAX(p.pub_year) AS last_year,
    COUNT(p.pmc_id) AS open_access_count,
    ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS oa_rate,
    ROUND(AVG(ref_counts.cited), 1) AS avg_citations
FROM publications p
LEFT JOIN authors a ON a.pmid = p.pmid AND a.author_order = 1
LEFT JOIN (
    SELECT cited_pmid, COUNT(*) AS cited
    FROM article_references GROUP BY cited_pmid
) ref_counts ON ref_counts.cited_pmid = p.pmid
WHERE p.journal_iso IS NOT NULL
GROUP BY p.journal_iso, p.journal_title
HAVING COUNT(*) >= 3
ORDER BY article_count DESC;


-- ── V4: Author Productivity & Impact ───────────────────────────────
CREATE OR REPLACE VIEW v_author_impact AS
SELECT
    a.last_name,
    a.fore_name,
    a.orcid,
    COUNT(DISTINCT a.pmid) AS total_papers,
    COUNT(DISTINCT a.pmid) FILTER (WHERE a.author_order = 1) AS first_author_papers,
    COUNT(DISTINCT a.pmid) FILTER (WHERE a.author_order = (
        SELECT MAX(a2.author_order) FROM authors a2 WHERE a2.pmid = a.pmid
    )) AS last_author_papers,
    MIN(p.pub_year) AS first_publication,
    MAX(p.pub_year) AS latest_publication,
    COUNT(DISTINCT p.journal_iso) AS journals_published_in,
    COALESCE(SUM(ref_counts.cited), 0) AS total_citations
FROM authors a
JOIN publications p ON p.pmid = a.pmid
LEFT JOIN (
    SELECT cited_pmid, COUNT(*) AS cited
    FROM article_references GROUP BY cited_pmid
) ref_counts ON ref_counts.cited_pmid = a.pmid
GROUP BY a.last_name, a.fore_name, a.orcid
HAVING COUNT(DISTINCT a.pmid) >= 2
ORDER BY total_papers DESC;


-- ── V5: MeSH Term Trends Over Time ────────────────────────────────
CREATE OR REPLACE VIEW v_mesh_trends AS
SELECT
    m.descriptor_name,
    m.descriptor_ui,
    p.pub_year,
    COUNT(*) AS usage_count,
    COUNT(*) FILTER (WHERE m.is_major_topic) AS major_topic_count,
    ROUND(100.0 * COUNT(*) FILTER (WHERE m.is_major_topic) / NULLIF(COUNT(*), 0), 1)
        AS major_topic_pct
FROM mesh_terms m
JOIN publications p ON p.pmid = m.pmid
GROUP BY m.descriptor_name, m.descriptor_ui, p.pub_year
ORDER BY m.descriptor_name, p.pub_year;


-- ── V6: Funding Landscape ──────────────────────────────────────────
CREATE OR REPLACE VIEW v_funding_landscape AS
SELECT
    g.agency,
    g.country,
    COUNT(DISTINCT g.pmid) AS funded_papers,
    COUNT(DISTINCT g.grant_id) AS unique_grants,
    MIN(p.pub_year) AS first_funded_year,
    MAX(p.pub_year) AS last_funded_year,
    COUNT(DISTINCT p.journal_iso) AS journals,
    COUNT(DISTINCT CONCAT(a.last_name, a.fore_name)) AS researchers_funded,
    COUNT(DISTINCT p.pmc_id) AS papers_in_pmc,
    ROUND(100.0 * COUNT(DISTINCT p.pmc_id) / NULLIF(COUNT(DISTINCT g.pmid), 0), 1)
        AS pmc_compliance_pct
FROM grants g
JOIN publications p ON p.pmid = g.pmid
LEFT JOIN authors a ON a.pmid = g.pmid AND a.author_order = 1
WHERE g.agency IS NOT NULL
GROUP BY g.agency, g.country
HAVING COUNT(DISTINCT g.pmid) >= 2
ORDER BY funded_papers DESC;


-- ── V7: International Collaboration Map ───────────────────────────
CREATE OR REPLACE VIEW v_collaboration_map AS
SELECT
    aa1.affiliation AS institution_1,
    aa2.affiliation AS institution_2,
    COUNT(DISTINCT a1.pmid) AS shared_papers
FROM authors a1
JOIN authors a2 ON a2.pmid = a1.pmid AND a2.id > a1.id
JOIN author_affiliations aa1 ON aa1.author_id = a1.id
JOIN author_affiliations aa2 ON aa2.author_id = a2.id
WHERE aa1.affiliation != aa2.affiliation
GROUP BY aa1.affiliation, aa2.affiliation
HAVING COUNT(DISTINCT a1.pmid) >= 2
ORDER BY shared_papers DESC;


-- ── V8: Publication Type Analysis ──────────────────────────────────
CREATE OR REPLACE VIEW v_publication_type_trends AS
SELECT
    pt.type_name,
    p.pub_year,
    COUNT(*) AS paper_count,
    COUNT(DISTINCT p.journal_iso) AS unique_journals,
    ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS oa_rate
FROM publication_types pt
JOIN publications p ON p.pmid = pt.pmid
GROUP BY pt.type_name, p.pub_year
ORDER BY pt.type_name, p.pub_year;


-- ── V9: Language Distribution ──────────────────────────────────────
CREATE OR REPLACE VIEW v_language_distribution AS
SELECT
    p.language,
    COUNT(*) AS paper_count,
    MIN(p.pub_year) AS first_year,
    MAX(p.pub_year) AS last_year,
    COUNT(DISTINCT p.journal_iso) AS unique_journals,
    ROUND(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER(), 0), 2) AS percentage
FROM publications p
GROUP BY p.language
ORDER BY paper_count DESC;


-- ── V10: Citation Network Summary ──────────────────────────────────
CREATE OR REPLACE VIEW v_citation_network AS
SELECT
    p.pmid,
    p.title,
    p.journal_iso,
    p.pub_year,
    COALESCE(incoming.cited_by, 0) AS times_cited,
    COALESCE(outgoing.cites, 0) AS references_made,
    CASE
        WHEN COALESCE(incoming.cited_by, 0) >= 50 THEN 'highly_cited'
        WHEN COALESCE(incoming.cited_by, 0) >= 10 THEN 'well_cited'
        WHEN COALESCE(incoming.cited_by, 0) >= 1 THEN 'cited'
        ELSE 'uncited'
    END AS citation_tier
FROM publications p
LEFT JOIN (
    SELECT cited_pmid, COUNT(*) AS cited_by
    FROM article_references GROUP BY cited_pmid
) incoming ON incoming.cited_pmid = p.pmid
LEFT JOIN (
    SELECT pmid, COUNT(*) AS cites
    FROM article_references GROUP BY pmid
) outgoing ON outgoing.pmid = p.pmid;


-- ── V11: Full-Text Enrichment Status ───────────────────────────────
CREATE OR REPLACE VIEW v_fulltext_status AS
SELECT
    p.pub_year,
    COUNT(*) AS total,
    COUNT(p.pmc_id) AS has_pmc_id,
    COUNT(ft.pmid) AS downloaded,
    COUNT(p.pmc_id) - COUNT(ft.pmid) AS pending_download,
    ROUND(AVG(ft.word_count)) AS avg_words,
    ROUND(AVG(ft.figures_count), 1) AS avg_figures,
    ROUND(AVG(ft.tables_count), 1) AS avg_tables,
    COUNT(ft.section_methods) AS has_methods_section,
    COUNT(ft.section_results) AS has_results_section
FROM publications p
LEFT JOIN full_texts ft ON ft.pmid = p.pmid
GROUP BY p.pub_year
ORDER BY p.pub_year;


-- ── V12: Keyword Co-occurrence ─────────────────────────────────────
-- Which keywords appear together frequently
CREATE OR REPLACE VIEW v_keyword_cooccurrence AS
SELECT
    k1.keyword AS keyword_1,
    k2.keyword AS keyword_2,
    COUNT(DISTINCT k1.pmid) AS cooccurrence_count
FROM keywords k1
JOIN keywords k2 ON k2.pmid = k1.pmid AND k2.id > k1.id
GROUP BY k1.keyword, k2.keyword
HAVING COUNT(DISTINCT k1.pmid) >= 3
ORDER BY cooccurrence_count DESC;


-- ── V13: MeSH Co-occurrence (for topic mapping) ───────────────────
CREATE OR REPLACE VIEW v_mesh_cooccurrence AS
SELECT
    m1.descriptor_name AS mesh_1,
    m2.descriptor_name AS mesh_2,
    COUNT(DISTINCT m1.pmid) AS cooccurrence_count
FROM mesh_terms m1
JOIN mesh_terms m2 ON m2.pmid = m1.pmid
    AND m2.descriptor_ui > m1.descriptor_ui
WHERE m1.is_major_topic = TRUE
  AND m2.is_major_topic = TRUE
GROUP BY m1.descriptor_name, m2.descriptor_name
HAVING COUNT(DISTINCT m1.pmid) >= 5
ORDER BY cooccurrence_count DESC;


-- ── V14: Recent Activity Feed ──────────────────────────────────────
CREATE OR REPLACE VIEW v_recent_activity AS
SELECT * FROM (
    SELECT
        'publication_loaded' AS event_type,
        pmid::TEXT AS record_id,
        LEFT(title, 100) AS description,
        loaded_at AS event_time
    FROM publications
    ORDER BY loaded_at DESC
    LIMIT 20
) pubs

UNION ALL

SELECT * FROM (
    SELECT
        'fulltext_downloaded' AS event_type,
        pmid::TEXT AS record_id,
        pmc_id || ' (' || word_count || ' words)' AS description,
        downloaded_at AS event_time
    FROM full_texts
    ORDER BY downloaded_at DESC
    LIMIT 10
) fts

UNION ALL

SELECT * FROM (
    SELECT
        'harvest_job' AS event_type,
        job_id::TEXT AS record_id,
        status || ': ' || LEFT(query_string, 80) AS description,
        created_at AS event_time
    FROM harvest_jobs
    ORDER BY created_at DESC
    LIMIT 5
) jobs

ORDER BY event_time DESC;


-- ── V15: Data Quality Report ───────────────────────────────────────
CREATE OR REPLACE VIEW v_data_quality AS
SELECT
    'Publications' AS table_name,
    COUNT(*) AS total_rows,
    COUNT(*) FILTER (WHERE title IS NULL) AS missing_title,
    COUNT(*) FILTER (WHERE abstract IS NULL) AS missing_abstract,
    COUNT(*) FILTER (WHERE doi IS NULL) AS missing_doi,
    COUNT(*) FILTER (WHERE journal_iso IS NULL) AS missing_journal,
    COUNT(*) FILTER (WHERE pub_year IS NULL OR pub_year = 1900) AS missing_year,
    COUNT(*) FILTER (WHERE language IS NULL) AS missing_language
FROM publications;


-- ── V16: Audit Trail Summary ───────────────────────────────────────
CREATE OR REPLACE VIEW v_audit_summary AS
SELECT
    DATE(changed_at) AS audit_date,
    table_name,
    operation,
    COUNT(*) AS changes,
    changed_by
FROM pubmed.audit_log
GROUP BY DATE(changed_at), table_name, operation, changed_by
ORDER BY audit_date DESC, changes DESC;


-- ── V17: Pipeline Health ───────────────────────────────────────────
CREATE OR REPLACE VIEW v_pipeline_health AS
SELECT
    'Harvest Jobs' AS component,
    COUNT(*) AS total,
    COUNT(*) FILTER (WHERE status = 'completed') AS successful,
    COUNT(*) FILTER (WHERE status = 'failed') AS failed,
    COUNT(*) FILTER (WHERE status = 'running') AS in_progress,
    MAX(completed_at) AS last_completed
FROM harvest_jobs

UNION ALL

SELECT
    'Load Batches',
    COUNT(*),
    COUNT(*) FILTER (WHERE status = 'loaded'),
    COUNT(*) FILTER (WHERE status = 'failed'),
    COUNT(*) FILTER (WHERE status IN ('staging', 'loading')),
    MAX(completed_at)
FROM load_batches

UNION ALL

SELECT
    'PMC Downloads',
    COUNT(*),
    COUNT(*) FILTER (WHERE status = 'parsed'),
    COUNT(*) FILTER (WHERE status = 'failed'),
    COUNT(*) FILTER (WHERE status = 'downloaded'),
    MAX(attempted_at)
FROM pmc_download_log;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON VIEW v_dashboard IS 'Executive dashboard — all key metrics in one row';
COMMENT ON VIEW v_yearly_trends IS 'Publication trends by year with OA rates';
COMMENT ON VIEW v_journal_rankings IS 'Journal rankings by article count and impact';
COMMENT ON VIEW v_author_impact IS 'Author productivity and citation impact';
COMMENT ON VIEW v_mesh_trends IS 'MeSH term usage trends over time';
COMMENT ON VIEW v_funding_landscape IS 'Funding agency analysis with PMC compliance';
COMMENT ON VIEW v_collaboration_map IS 'Institution-to-institution collaboration network';
COMMENT ON VIEW v_publication_type_trends IS 'Publication type trends by year';
COMMENT ON VIEW v_language_distribution IS 'Language breakdown of all publications';
COMMENT ON VIEW v_citation_network IS 'Citation tiers for every paper';
COMMENT ON VIEW v_fulltext_status IS 'Full-text download progress by year';
COMMENT ON VIEW v_keyword_cooccurrence IS 'Keywords that appear together frequently';
COMMENT ON VIEW v_mesh_cooccurrence IS 'Major MeSH terms that co-occur (for topic mapping)';
COMMENT ON VIEW v_recent_activity IS 'Latest activity feed across all pipeline components';
COMMENT ON VIEW v_data_quality IS 'Data completeness report';
COMMENT ON VIEW v_audit_summary IS 'Audit trail summary by date and table';
COMMENT ON VIEW v_pipeline_health IS 'Pipeline health across harvest, load, and PMC download';
COMMENT ON TABLE audit_log IS 'Audit trail for tracking all data changes';
