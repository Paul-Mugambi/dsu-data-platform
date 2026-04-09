-- ============================================
-- 13: OpenAlex Lookups, Triggers, Functions & Views
-- Completes the OpenAlex component to match
-- MEDLINE standard
-- ============================================

SET search_path TO pubmed, public;


-- ============================================
-- LOOKUP TABLES
-- ============================================

-- ── OA Status Reference ────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_oa_status_ref (
    oa_status           VARCHAR(20)     PRIMARY KEY,
    display_name        TEXT            NOT NULL,
    description         TEXT,
    color_hex           VARCHAR(7),
    is_open             BOOLEAN         DEFAULT FALSE
);

INSERT INTO openalex_oa_status_ref VALUES
('gold',    'Gold OA',    'Published in a fully OA journal (e.g., PLOS ONE, BMJ Open). Free to read on publisher site.',    '#F9A825', TRUE),
('green',   'Green OA',   'Self-archived version available in a repository (e.g., PMC, institutional repo). Publisher version may be paywalled.', '#4CAF50', TRUE),
('hybrid',  'Hybrid OA',  'Published OA in a subscription journal. Author/funder paid APC for open access.',              '#FF9800', TRUE),
('bronze',  'Bronze OA',  'Free to read on publisher site but no open license. Publisher can remove access anytime.',      '#795548', TRUE),
('closed',  'Closed',     'Paywalled. Requires subscription or purchase to access.',                                        '#9E9E9E', FALSE),
('diamond', 'Diamond OA', 'Published in a journal that charges no APCs and is free to read. Fully open, no fees.',         '#00BCD4', TRUE)
ON CONFLICT (oa_status) DO NOTHING;


-- ── Work Type Reference ────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_work_type_ref (
    work_type           VARCHAR(50)     PRIMARY KEY,
    display_name        TEXT            NOT NULL,
    description         TEXT,
    is_primary_research BOOLEAN         DEFAULT FALSE
);

INSERT INTO openalex_work_type_ref VALUES
('article',         'Journal Article',      'Original research published in a journal',                 TRUE),
('review',          'Review',               'Systematic or narrative review of existing literature',     FALSE),
('book-chapter',    'Book Chapter',         'Chapter within a published book',                          TRUE),
('book',            'Book',                 'Monograph or edited volume',                               FALSE),
('dissertation',    'Dissertation',         'PhD or Masters thesis',                                    TRUE),
('preprint',        'Preprint',             'Pre-publication manuscript (e.g., bioRxiv, medRxiv)',      TRUE),
('dataset',         'Dataset',              'Published dataset',                                        FALSE),
('editorial',       'Editorial',            'Editorial or opinion piece',                               FALSE),
('erratum',         'Erratum',              'Correction or erratum notice',                             FALSE),
('letter',          'Letter',               'Letter to the editor or correspondence',                   FALSE),
('retraction',      'Retraction',           'Retraction notice',                                        FALSE),
('report',          'Report',               'Technical or policy report',                               TRUE),
('standard',        'Standard',             'Technical standard document',                              FALSE),
('peer-review',     'Peer Review',          'Published peer review',                                    FALSE),
('other',           'Other',                'Other work types',                                         FALSE)
ON CONFLICT (work_type) DO NOTHING;


-- ── Institution Type Reference ─────────────────────────────────────
CREATE TABLE IF NOT EXISTS openalex_institution_type_ref (
    institution_type    VARCHAR(50)     PRIMARY KEY,
    display_name        TEXT            NOT NULL,
    description         TEXT,
    is_academic         BOOLEAN         DEFAULT FALSE
);

INSERT INTO openalex_institution_type_ref VALUES
('education',   'Education',    'University, college, or other educational institution',         TRUE),
('healthcare',  'Healthcare',   'Hospital, medical center, or health system',                   FALSE),
('company',     'Company',      'Private sector company or corporation',                        FALSE),
('government',  'Government',   'Government agency or ministry',                                FALSE),
('nonprofit',   'Nonprofit',    'NGO, foundation, or nonprofit organization',                   FALSE),
('facility',    'Facility',     'Research facility, laboratory, or observatory',                 TRUE),
('archive',     'Archive',      'Library, archive, or museum',                                  FALSE),
('other',       'Other',        'Other institution types',                                      FALSE)
ON CONFLICT (institution_type) DO NOTHING;


-- ── Country Enrichment for OpenAlex ────────────────────────────────
-- Maps ISO 2-letter codes to full country info
-- Reuses country_reference from MEDLINE where possible
CREATE TABLE IF NOT EXISTS openalex_country_map (
    iso_alpha2          VARCHAR(5)      PRIMARY KEY,
    country_name        VARCHAR(100)    NOT NULL,
    region              VARCHAR(100),
    sub_region          VARCHAR(100),
    continent           VARCHAR(50),
    is_global_south     BOOLEAN         DEFAULT FALSE
);

INSERT INTO openalex_country_map (iso_alpha2, country_name, region, continent, is_global_south) VALUES
('US', 'United States',    'Northern America',   'North America', FALSE),
('GB', 'United Kingdom',   'Northern Europe',    'Europe',        FALSE),
('DE', 'Germany',          'Western Europe',     'Europe',        FALSE),
('FR', 'France',           'Western Europe',     'Europe',        FALSE),
('NL', 'Netherlands',      'Western Europe',     'Europe',        FALSE),
('CH', 'Switzerland',      'Western Europe',     'Europe',        FALSE),
('IT', 'Italy',            'Southern Europe',    'Europe',        FALSE),
('ES', 'Spain',            'Southern Europe',    'Europe',        FALSE),
('JP', 'Japan',            'Eastern Asia',       'Asia',          FALSE),
('CN', 'China',            'Eastern Asia',       'Asia',          TRUE),
('IN', 'India',            'Southern Asia',      'Asia',          TRUE),
('AU', 'Australia',        'Oceania',            'Oceania',       FALSE),
('CA', 'Canada',           'Northern America',   'North America', FALSE),
('BR', 'Brazil',           'South America',      'South America', TRUE),
('KR', 'South Korea',      'Eastern Asia',       'Asia',          FALSE),
('SE', 'Sweden',           'Northern Europe',    'Europe',        FALSE),
('DK', 'Denmark',          'Northern Europe',    'Europe',        FALSE),
('BE', 'Belgium',          'Western Europe',     'Europe',        FALSE),
('KE', 'Kenya',            'Eastern Africa',     'Africa',        TRUE),
('ZA', 'South Africa',     'Southern Africa',    'Africa',        TRUE),
('NG', 'Nigeria',          'Western Africa',     'Africa',        TRUE),
('GH', 'Ghana',            'Western Africa',     'Africa',        TRUE),
('TZ', 'Tanzania',         'Eastern Africa',     'Africa',        TRUE),
('CI', 'Cote d''Ivoire',   'Western Africa',     'Africa',        TRUE),
('SN', 'Senegal',          'Western Africa',     'Africa',        TRUE),
('ET', 'Ethiopia',         'Eastern Africa',     'Africa',        TRUE),
('UG', 'Uganda',           'Eastern Africa',     'Africa',        TRUE),
('MW', 'Malawi',           'Eastern Africa',     'Africa',        TRUE),
('MZ', 'Mozambique',       'Eastern Africa',     'Africa',        TRUE),
('BF', 'Burkina Faso',     'Western Africa',     'Africa',        TRUE),
('ML', 'Mali',             'Western Africa',     'Africa',        TRUE),
('CM', 'Cameroon',         'Central Africa',     'Africa',        TRUE),
('EG', 'Egypt',            'Northern Africa',    'Africa',        TRUE),
('MA', 'Morocco',          'Northern Africa',    'Africa',        TRUE),
('TN', 'Tunisia',          'Northern Africa',    'Africa',        TRUE),
('RW', 'Rwanda',           'Eastern Africa',     'Africa',        TRUE)
ON CONFLICT (iso_alpha2) DO NOTHING;


-- ============================================
-- TRIGGERS
-- ============================================

-- ── Auto-normalize DOI on OpenAlex insert ──────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_oa_normalize_doi()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.doi IS NOT NULL THEN
        NEW.doi := LOWER(TRIM(NEW.doi));
        NEW.doi := REPLACE(NEW.doi, 'https://doi.org/', '');
        NEW.doi := REPLACE(NEW.doi, 'http://doi.org/', '');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_oa_normalize_doi
    BEFORE INSERT OR UPDATE OF doi ON openalex_works
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_oa_normalize_doi();


-- ── Auto-match PMID from publications table ────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_oa_match_pmid()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.pmid IS NULL AND NEW.doi IS NOT NULL THEN
        SELECT p.pmid INTO NEW.pmid
        FROM pubmed.publications p
        WHERE LOWER(p.doi) = LOWER(NEW.doi)
        LIMIT 1;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_oa_match_pmid
    BEFORE INSERT ON openalex_works
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_oa_match_pmid();


-- ── Auto-update timestamp ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_oa_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at := NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_oa_updated_at
    BEFORE UPDATE ON openalex_works
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_oa_updated_at();


-- ── Audit log for OpenAlex ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_oa_audit()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, new_values)
        VALUES ('openalex_works', 'INSERT', NEW.openalex_id,
            jsonb_build_object('doi', NEW.doi, 'cited_by_count', NEW.cited_by_count, 'oa_status', NEW.oa_status));
    ELSIF TG_OP = 'UPDATE' THEN
        IF OLD.cited_by_count IS DISTINCT FROM NEW.cited_by_count
            OR OLD.oa_status IS DISTINCT FROM NEW.oa_status
            OR OLD.is_retracted IS DISTINCT FROM NEW.is_retracted THEN
            INSERT INTO pubmed.audit_log (table_name, operation, record_id, old_values, new_values)
            VALUES ('openalex_works', 'UPDATE', NEW.openalex_id,
                jsonb_build_object('cited_by_count', OLD.cited_by_count, 'oa_status', OLD.oa_status, 'is_retracted', OLD.is_retracted),
                jsonb_build_object('cited_by_count', NEW.cited_by_count, 'oa_status', NEW.oa_status, 'is_retracted', NEW.is_retracted));
        END IF;
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, old_values)
        VALUES ('openalex_works', 'DELETE', OLD.openalex_id,
            jsonb_build_object('doi', OLD.doi, 'cited_by_count', OLD.cited_by_count));
    END IF;
    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_oa_audit
    AFTER INSERT OR UPDATE OR DELETE ON openalex_works
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_oa_audit();


-- ── Auto-normalize OpenAlex author ORCID ───────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_oa_normalize_orcid()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.orcid IS NOT NULL THEN
        NEW.orcid := TRIM(NEW.orcid);
        NEW.orcid := REPLACE(NEW.orcid, 'https://orcid.org/', '');
        NEW.orcid := REPLACE(NEW.orcid, 'http://orcid.org/', '');
    END IF;
    IF NEW.institution_ror IS NOT NULL THEN
        NEW.institution_ror := TRIM(NEW.institution_ror);
        NEW.institution_ror := REPLACE(NEW.institution_ror, 'https://ror.org/', '');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_oa_normalize_orcid
    BEFORE INSERT OR UPDATE ON openalex_authors
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_oa_normalize_orcid();


-- ============================================
-- FUNCTIONS
-- ============================================

-- ── H-Index using OpenAlex citations (more accurate) ───────────────
CREATE OR REPLACE FUNCTION pubmed.oa_h_index(
    author_last TEXT,
    author_fore TEXT DEFAULT NULL
)
RETURNS TABLE (
    author_name TEXT,
    total_papers BIGINT,
    total_citations BIGINT,
    h_index INTEGER,
    avg_citations NUMERIC,
    max_citations INTEGER,
    i10_index BIGINT
) AS $$
DECLARE
    h INTEGER := 0;
BEGIN
    CREATE TEMP TABLE _oa_author_papers ON COMMIT DROP AS
    SELECT
        oa.openalex_id,
        oa.cited_by_count AS citations,
        ROW_NUMBER() OVER (ORDER BY oa.cited_by_count DESC) AS rank
    FROM openalex_works oa
    JOIN publications p ON LOWER(p.doi) = LOWER(oa.doi)
    JOIN authors a ON a.pmid = p.pmid
    WHERE a.last_name = author_last
      AND (author_fore IS NULL OR a.fore_name = author_fore);

    SELECT COALESCE(MAX(rank), 0)::INTEGER INTO h
    FROM _oa_author_papers
    WHERE citations >= rank;

    RETURN QUERY
    SELECT
        author_last || COALESCE(', ' || author_fore, ''),
        COUNT(*)::BIGINT,
        SUM(citations)::BIGINT,
        h,
        ROUND(AVG(citations), 1),
        MAX(citations)::INTEGER,
        COUNT(*) FILTER (WHERE citations >= 10)::BIGINT
    FROM _oa_author_papers;
END;
$$ LANGUAGE plpgsql;


-- ── Citation Velocity (citations per year since publication) ───────
CREATE OR REPLACE FUNCTION pubmed.citation_velocity(
    mesh_filter TEXT DEFAULT NULL,
    min_years INTEGER DEFAULT 2,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    pub_year SMALLINT,
    years_since_pub NUMERIC,
    total_citations INTEGER,
    citations_per_year NUMERIC,
    velocity_tier TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid, p.title, p.pub_year,
        ROUND(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) AS years_since_pub,
        oa.cited_by_count AS total_citations,
        ROUND(oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0), 1) AS citations_per_year,
        CASE
            WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 20 THEN 'rapid'
            WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 5 THEN 'steady'
            WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 1 THEN 'moderate'
            ELSE 'slow'
        END AS velocity_tier
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE (EXTRACT(YEAR FROM NOW()) - p.pub_year) >= min_years
      AND (mesh_filter IS NULL OR EXISTS (
          SELECT 1 FROM mesh_terms m
          WHERE m.pmid = p.pmid AND m.descriptor_name ILIKE mesh_filter AND m.is_major_topic = TRUE
      ))
    ORDER BY citations_per_year DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Collaboration Network by Institution ───────────────────────────
CREATE OR REPLACE FUNCTION pubmed.institution_collaboration(
    institution_filter TEXT DEFAULT NULL,
    country_filter VARCHAR DEFAULT NULL,
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    institution_1 TEXT,
    country_1 VARCHAR,
    institution_2 TEXT,
    country_2 VARCHAR,
    shared_papers BIGINT,
    avg_citations NUMERIC,
    first_collab SMALLINT,
    last_collab SMALLINT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        a1.institution_name,
        a1.institution_country,
        a2.institution_name,
        a2.institution_country,
        COUNT(DISTINCT a1.openalex_work_id)::BIGINT,
        ROUND(AVG(oa.cited_by_count), 1),
        MIN(oa.publication_year),
        MAX(oa.publication_year)
    FROM openalex_authors a1
    JOIN openalex_authors a2 ON a2.openalex_work_id = a1.openalex_work_id
        AND a2.institution_name > a1.institution_name
    JOIN openalex_works oa ON oa.openalex_id = a1.openalex_work_id
    WHERE a1.institution_name IS NOT NULL
      AND a2.institution_name IS NOT NULL
      AND (institution_filter IS NULL
          OR a1.institution_name ILIKE '%' || institution_filter || '%'
          OR a2.institution_name ILIKE '%' || institution_filter || '%')
      AND (country_filter IS NULL
          OR a1.institution_country = country_filter
          OR a2.institution_country = country_filter)
    GROUP BY a1.institution_name, a1.institution_country,
             a2.institution_name, a2.institution_country
    HAVING COUNT(DISTINCT a1.openalex_work_id) >= 2
    ORDER BY shared_papers DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Retraction Checker ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.retraction_check()
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    doi VARCHAR,
    journal VARCHAR,
    pub_year SMALLINT,
    cited_by_count INTEGER,
    openalex_id VARCHAR,
    retraction_source TEXT
) AS $$
BEGIN
    RETURN QUERY

    -- From OpenAlex flag
    SELECT
        p.pmid, p.title, p.doi, p.journal_iso, p.pub_year,
        oa.cited_by_count, oa.openalex_id,
        'OpenAlex is_retracted flag'::TEXT
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE oa.is_retracted = TRUE

    UNION

    -- From PubMed publication type
    SELECT
        p.pmid, p.title, p.doi, p.journal_iso, p.pub_year,
        COALESCE(oa.cited_by_count, 0), oa.openalex_id,
        'PubMed publication type'::TEXT
    FROM publications p
    JOIN publication_types pt ON pt.pmid = p.pmid
    LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE pt.type_name IN ('Retracted Publication', 'Retraction of Publication')

    ORDER BY pub_year DESC;
END;
$$ LANGUAGE plpgsql;


-- ── Compare PubMed vs OpenAlex Metadata ────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.compare_pubmed_openalex(
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid BIGINT,
    doi VARCHAR,
    field TEXT,
    pubmed_value TEXT,
    openalex_value TEXT,
    match BOOLEAN
) AS $$
BEGIN
    RETURN QUERY

    -- Title comparison
    SELECT p.pmid, p.doi, 'title'::TEXT,
        LEFT(p.title, 100), LEFT(oa.title, 100),
        LOWER(p.title) = LOWER(oa.title)
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE LOWER(p.title) != LOWER(oa.title)

    UNION ALL

    -- Year comparison
    SELECT p.pmid, p.doi, 'pub_year'::TEXT,
        p.pub_year::TEXT, oa.publication_year::TEXT,
        p.pub_year = oa.publication_year
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE p.pub_year != oa.publication_year

    UNION ALL

    -- OA status: PubMed PMC vs OpenAlex
    SELECT p.pmid, p.doi, 'open_access'::TEXT,
        CASE WHEN p.pmc_id IS NOT NULL THEN 'has PMC' ELSE 'no PMC' END,
        oa.oa_status,
        (p.pmc_id IS NOT NULL) = oa.is_oa
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE (p.pmc_id IS NOT NULL) != oa.is_oa

    ORDER BY pmid
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Funder Impact: citations per funding agency ────────────────────
CREATE OR REPLACE FUNCTION pubmed.funder_citation_impact(
    min_papers INTEGER DEFAULT 5,
    max_results INTEGER DEFAULT 30
)
RETURNS TABLE (
    funder TEXT,
    funder_country VARCHAR,
    funded_papers BIGINT,
    avg_citations NUMERIC,
    median_citations NUMERIC,
    total_citations BIGINT,
    oa_rate NUMERIC,
    top_cited_title TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        g.agency,
        g.country,
        COUNT(DISTINCT g.pmid)::BIGINT,
        ROUND(AVG(oa.cited_by_count), 1),
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY oa.cited_by_count),
        SUM(oa.cited_by_count)::BIGINT,
        ROUND(100.0 * COUNT(*) FILTER (WHERE oa.is_oa) / NULLIF(COUNT(*), 0), 1),
        (ARRAY_AGG(p.title ORDER BY oa.cited_by_count DESC))[1]
    FROM grants g
    JOIN publications p ON p.pmid = g.pmid
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE g.agency IS NOT NULL
    GROUP BY g.agency, g.country
    HAVING COUNT(DISTINCT g.pmid) >= min_papers
    ORDER BY avg_citations DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── OpenAlex Data Quality Report ───────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.oa_data_quality()
RETURNS TABLE (
    check_name TEXT,
    status TEXT,
    count BIGINT,
    details TEXT
) AS $$
BEGIN
    RETURN QUERY

    SELECT 'DOI match rate'::TEXT,
        CASE WHEN ROUND(100.0 * COUNT(oa.openalex_id) / NULLIF(COUNT(p.doi), 0), 1) > 80 THEN 'PASS' ELSE 'WARN' END,
        COUNT(oa.openalex_id)::BIGINT,
        ROUND(100.0 * COUNT(oa.openalex_id) / NULLIF(COUNT(p.doi), 0), 1) || '% of DOIs matched'
    FROM publications p
    LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE p.doi IS NOT NULL

    UNION ALL

    SELECT 'Publications without DOI',
        CASE WHEN COUNT(*) * 100.0 / NULLIF((SELECT COUNT(*) FROM publications), 0) < 20 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Cannot be matched to OpenAlex without DOI'
    FROM publications WHERE doi IS NULL

    UNION ALL

    SELECT 'Retracted papers',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Papers flagged as retracted in OpenAlex'
    FROM openalex_works WHERE is_retracted = TRUE

    UNION ALL

    SELECT 'Title mismatches',
        'INFO'::TEXT,
        COUNT(*)::BIGINT,
        'PubMed and OpenAlex titles differ (review manually)'
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE LOWER(p.title) != LOWER(oa.title) AND p.title IS NOT NULL AND oa.title IS NOT NULL

    UNION ALL

    SELECT 'Year mismatches',
        'INFO'::TEXT,
        COUNT(*)::BIGINT,
        'PubMed and OpenAlex pub years differ'
    FROM publications p
    JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    WHERE p.pub_year != oa.publication_year

    UNION ALL

    SELECT 'Missing institution data',
        'INFO'::TEXT,
        COUNT(DISTINCT openalex_work_id)::BIGINT,
        'Works where at least one author has no institution'
    FROM openalex_authors WHERE institution_name IS NULL

    UNION ALL

    SELECT 'Pending DOIs',
        'INFO'::TEXT,
        COUNT(*)::BIGINT,
        'DOIs not yet fetched from OpenAlex'
    FROM publications p
    LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
    LEFT JOIN openalex_fetch_log fl ON LOWER(fl.doi) = LOWER(p.doi)
    WHERE p.doi IS NOT NULL AND oa.openalex_id IS NULL AND fl.id IS NULL;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- VIEWS
-- ============================================

-- ── Collaboration by Country ───────────────────────────────────────
CREATE OR REPLACE VIEW v_collaboration_by_country AS
SELECT
    a1.institution_country AS country_1,
    cm1.country_name AS country_name_1,
    a2.institution_country AS country_2,
    cm2.country_name AS country_name_2,
    COUNT(DISTINCT a1.openalex_work_id) AS shared_papers,
    ROUND(AVG(oa.cited_by_count), 1) AS avg_citations
FROM openalex_authors a1
JOIN openalex_authors a2 ON a2.openalex_work_id = a1.openalex_work_id
    AND a2.institution_country > a1.institution_country
JOIN openalex_works oa ON oa.openalex_id = a1.openalex_work_id
LEFT JOIN openalex_country_map cm1 ON cm1.iso_alpha2 = a1.institution_country
LEFT JOIN openalex_country_map cm2 ON cm2.iso_alpha2 = a2.institution_country
WHERE a1.institution_country IS NOT NULL
  AND a2.institution_country IS NOT NULL
GROUP BY a1.institution_country, cm1.country_name,
         a2.institution_country, cm2.country_name
HAVING COUNT(DISTINCT a1.openalex_work_id) >= 2
ORDER BY shared_papers DESC;


-- ── Citation Velocity View ─────────────────────────────────────────
CREATE OR REPLACE VIEW v_citation_velocity AS
SELECT
    p.pmid, p.title, p.journal_iso, p.pub_year,
    oa.cited_by_count,
    ROUND(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) AS years_since,
    ROUND(oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0), 1) AS per_year,
    CASE
        WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 20 THEN 'rapid'
        WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 5 THEN 'steady'
        WHEN oa.cited_by_count::NUMERIC / NULLIF(EXTRACT(YEAR FROM NOW()) - p.pub_year, 0) >= 1 THEN 'moderate'
        ELSE 'slow'
    END AS velocity
FROM publications p
JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
WHERE p.pub_year < EXTRACT(YEAR FROM NOW());


-- ── Retracted Papers ───────────────────────────────────────────────
CREATE OR REPLACE VIEW v_retracted_papers AS
SELECT
    p.pmid, p.title, p.doi, p.journal_iso, p.pub_year,
    oa.cited_by_count,
    oa.openalex_id,
    CASE
        WHEN oa.is_retracted THEN 'OpenAlex'
        WHEN pt.type_name IS NOT NULL THEN 'PubMed'
        ELSE 'Unknown'
    END AS flagged_by
FROM publications p
LEFT JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
LEFT JOIN publication_types pt ON pt.pmid = p.pmid
    AND pt.type_name IN ('Retracted Publication', 'Retraction of Publication')
WHERE oa.is_retracted = TRUE OR pt.type_name IS NOT NULL;


-- ── Author → Institution Map ───────────────────────────────────────
CREATE OR REPLACE VIEW v_author_institution_map AS
SELECT
    oaa.author_name,
    oaa.orcid,
    oaa.institution_name,
    oaa.institution_ror,
    oaa.institution_country,
    cm.country_name,
    cm.continent,
    itr.display_name AS institution_type,
    COUNT(DISTINCT oaa.openalex_work_id) AS papers,
    ROUND(AVG(oa.cited_by_count), 1) AS avg_citations
FROM openalex_authors oaa
JOIN openalex_works oa ON oa.openalex_id = oaa.openalex_work_id
LEFT JOIN openalex_country_map cm ON cm.iso_alpha2 = oaa.institution_country
LEFT JOIN openalex_institution_type_ref itr ON itr.institution_type = oaa.institution_type
WHERE oaa.author_name IS NOT NULL
GROUP BY oaa.author_name, oaa.orcid, oaa.institution_name, oaa.institution_ror,
         oaa.institution_country, cm.country_name, cm.continent, itr.display_name
ORDER BY papers DESC;


-- ── OpenAlex Data Quality View ─────────────────────────────────────
CREATE OR REPLACE VIEW v_openalex_data_quality AS
SELECT
    'Total OpenAlex works' AS metric,
    COUNT(*)::TEXT AS value FROM openalex_works
UNION ALL
SELECT 'Matched to PubMed PMID',
    COUNT(*)::TEXT FROM openalex_works WHERE pmid IS NOT NULL
UNION ALL
SELECT 'Missing institution data',
    COUNT(DISTINCT openalex_work_id)::TEXT FROM openalex_authors WHERE institution_name IS NULL
UNION ALL
SELECT 'Retracted papers',
    COUNT(*)::TEXT FROM openalex_works WHERE is_retracted = TRUE
UNION ALL
SELECT 'Avg citations per paper',
    ROUND(AVG(cited_by_count), 1)::TEXT FROM openalex_works
UNION ALL
SELECT 'Open access rate',
    ROUND(100.0 * COUNT(*) FILTER (WHERE is_oa) / NULLIF(COUNT(*), 0), 1) || '%' FROM openalex_works;


-- ── Yearly Citation Trends ─────────────────────────────────────────
CREATE OR REPLACE VIEW v_yearly_citation_trends AS
SELECT
    p.pub_year,
    COUNT(*) AS papers,
    ROUND(AVG(oa.cited_by_count), 1) AS avg_citations,
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY oa.cited_by_count) AS median_citations,
    MAX(oa.cited_by_count) AS max_citations,
    SUM(oa.cited_by_count) AS total_citations,
    COUNT(*) FILTER (WHERE oa.cited_by_count >= 100) AS highly_cited,
    COUNT(*) FILTER (WHERE oa.cited_by_count = 0) AS uncited,
    ROUND(100.0 * COUNT(*) FILTER (WHERE oa.is_oa) / NULLIF(COUNT(*), 0), 1) AS oa_pct
FROM publications p
JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
GROUP BY p.pub_year
ORDER BY p.pub_year;


-- ── Funder Impact View ─────────────────────────────────────────────
CREATE OR REPLACE VIEW v_funder_impact AS
SELECT
    g.agency,
    g.country,
    COUNT(DISTINCT g.pmid) AS funded_papers,
    ROUND(AVG(oa.cited_by_count), 1) AS avg_citations,
    SUM(oa.cited_by_count) AS total_citations,
    ROUND(100.0 * COUNT(*) FILTER (WHERE oa.is_oa) / NULLIF(COUNT(*), 0), 1) AS oa_rate,
    COUNT(*) FILTER (WHERE oa.cited_by_count >= 100) AS highly_cited_papers
FROM grants g
JOIN publications p ON p.pmid = g.pmid
JOIN openalex_works oa ON LOWER(p.doi) = LOWER(oa.doi)
WHERE g.agency IS NOT NULL
GROUP BY g.agency, g.country
HAVING COUNT(DISTINCT g.pmid) >= 3
ORDER BY avg_citations DESC;


-- ── Global South Research Output ───────────────────────────────────
CREATE OR REPLACE VIEW v_global_south_output AS
SELECT
    cm.country_name,
    cm.iso_alpha2,
    cm.continent,
    COUNT(DISTINCT oaa.openalex_work_id) AS papers,
    COUNT(DISTINCT oaa.openalex_author_id) AS researchers,
    COUNT(DISTINCT oaa.institution_name) AS institutions,
    ROUND(AVG(oa.cited_by_count), 1) AS avg_citations,
    ROUND(100.0 * COUNT(*) FILTER (WHERE oa.is_oa) / NULLIF(COUNT(*), 0), 1) AS oa_rate
FROM openalex_authors oaa
JOIN openalex_works oa ON oa.openalex_id = oaa.openalex_work_id
JOIN openalex_country_map cm ON cm.iso_alpha2 = oaa.institution_country
WHERE cm.is_global_south = TRUE
GROUP BY cm.country_name, cm.iso_alpha2, cm.continent
ORDER BY papers DESC;


-- ── Updated Pipeline Health ────────────────────────────────────────
CREATE OR REPLACE VIEW v_pipeline_health AS
SELECT 'Harvest Jobs' AS component,
    COUNT(*) AS total, COUNT(*) FILTER (WHERE status='completed') AS successful,
    COUNT(*) FILTER (WHERE status='failed') AS failed,
    COUNT(*) FILTER (WHERE status='running') AS in_progress,
    MAX(completed_at) AS last_completed
FROM harvest_jobs
UNION ALL
SELECT 'Load Batches', COUNT(*), COUNT(*) FILTER (WHERE status='loaded'),
    COUNT(*) FILTER (WHERE status='failed'), COUNT(*) FILTER (WHERE status IN ('staging','loading')), MAX(completed_at)
FROM load_batches
UNION ALL
SELECT 'PMC Downloads', COUNT(*), COUNT(*) FILTER (WHERE status='parsed'),
    COUNT(*) FILTER (WHERE status='failed'), COUNT(*) FILTER (WHERE status='downloaded'), MAX(attempted_at)
FROM pmc_download_log
UNION ALL
SELECT 'Bookshelf', (SELECT COUNT(*) FROM books), (SELECT COUNT(*) FROM books),
    0::BIGINT, 0::BIGINT, (SELECT MAX(loaded_at) FROM books)
UNION ALL
SELECT 'OpenAlex Enrichment', COUNT(*), COUNT(*) FILTER (WHERE status='fetched'),
    COUNT(*) FILTER (WHERE status='failed'), COUNT(*) FILTER (WHERE status='pending'), MAX(fetched_at)
FROM openalex_fetch_log;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON TABLE openalex_oa_status_ref IS 'Open Access status definitions (gold, green, hybrid, bronze, closed, diamond)';
COMMENT ON TABLE openalex_work_type_ref IS 'OpenAlex work type classifications';
COMMENT ON TABLE openalex_institution_type_ref IS 'Institution type definitions (education, healthcare, company, etc.)';
COMMENT ON TABLE openalex_country_map IS 'ISO country codes with region, continent, and Global South flag';
COMMENT ON FUNCTION pubmed.oa_h_index IS 'H-index using OpenAlex citation counts (more accurate than PubMed internal refs)';
COMMENT ON FUNCTION pubmed.citation_velocity IS 'Citations per year since publication — identifies fast-impact papers';
COMMENT ON FUNCTION pubmed.institution_collaboration IS 'Inter-institutional collaboration network from OpenAlex affiliations';
COMMENT ON FUNCTION pubmed.retraction_check IS 'Find retracted papers from both OpenAlex and PubMed flags';
COMMENT ON FUNCTION pubmed.compare_pubmed_openalex IS 'Compare metadata between PubMed and OpenAlex — find discrepancies';
COMMENT ON FUNCTION pubmed.funder_citation_impact IS 'Citation impact by funding agency using OpenAlex counts';
COMMENT ON FUNCTION pubmed.oa_data_quality IS 'Data quality report for OpenAlex enrichment';
COMMENT ON VIEW v_collaboration_by_country IS 'International research collaboration network by country';
COMMENT ON VIEW v_citation_velocity IS 'Citations per year — identifies rapidly impactful papers';
COMMENT ON VIEW v_retracted_papers IS 'All retracted papers from both PubMed and OpenAlex sources';
COMMENT ON VIEW v_author_institution_map IS 'Author to institution mapping with country and type';
COMMENT ON VIEW v_openalex_data_quality IS 'Quick data quality metrics for OpenAlex data';
COMMENT ON VIEW v_yearly_citation_trends IS 'Citation metrics by publication year';
COMMENT ON VIEW v_funder_impact IS 'Funding agency citation impact analysis';
COMMENT ON VIEW v_global_south_output IS 'Research output from Global South countries';
