-- ============================================
-- 08: PMC Lookup Tables & Functions
-- Reference data + smart search functions
-- ============================================

SET search_path TO pubmed, public;


-- ============================================
-- LOOKUP TABLES
-- ============================================

-- ── License Types ──────────────────────────────────────────────────
-- What you can and can't do with PMC articles
CREATE TABLE IF NOT EXISTS pmc_license_types (
    license_code        VARCHAR(50)     PRIMARY KEY,
    license_name        TEXT            NOT NULL,
    allows_commercial   BOOLEAN         DEFAULT FALSE,
    allows_derivatives  BOOLEAN         DEFAULT FALSE,
    allows_text_mining  BOOLEAN         DEFAULT FALSE,
    requires_attribution BOOLEAN        DEFAULT TRUE,
    description         TEXT,
    url                 TEXT
);

INSERT INTO pmc_license_types VALUES
('CC-BY',       'Creative Commons Attribution',
    TRUE, TRUE, TRUE, TRUE,
    'Free to share and adapt, even commercially, with attribution',
    'https://creativecommons.org/licenses/by/4.0/'),
('CC-BY-SA',    'Creative Commons Attribution-ShareAlike',
    TRUE, TRUE, TRUE, TRUE,
    'Free to share and adapt with attribution, derivatives must use same license',
    'https://creativecommons.org/licenses/by-sa/4.0/'),
('CC-BY-NC',    'Creative Commons Attribution-NonCommercial',
    FALSE, TRUE, TRUE, TRUE,
    'Free to share and adapt for non-commercial use with attribution',
    'https://creativecommons.org/licenses/by-nc/4.0/'),
('CC-BY-NC-SA', 'Creative Commons Attribution-NonCommercial-ShareAlike',
    FALSE, TRUE, TRUE, TRUE,
    'Non-commercial use, derivatives must use same license',
    'https://creativecommons.org/licenses/by-nc-sa/4.0/'),
('CC-BY-NC-ND', 'Creative Commons Attribution-NonCommercial-NoDerivatives',
    FALSE, FALSE, TRUE, TRUE,
    'Non-commercial use only, no modifications allowed',
    'https://creativecommons.org/licenses/by-nc-nd/4.0/'),
('CC-BY-ND',    'Creative Commons Attribution-NoDerivatives',
    TRUE, FALSE, TRUE, TRUE,
    'Free to share commercially but no modifications',
    'https://creativecommons.org/licenses/by-nd/4.0/'),
('CC0',         'Creative Commons Zero / Public Domain',
    TRUE, TRUE, TRUE, FALSE,
    'No rights reserved, public domain',
    'https://creativecommons.org/publicdomain/zero/1.0/'),
('NIH-PA',      'NIH Public Access Author Manuscript',
    FALSE, FALSE, TRUE, TRUE,
    'Author manuscript deposited per NIH policy, publisher copyright applies',
    NULL),
('PUBLISHER',   'Publisher-specific license',
    FALSE, FALSE, FALSE, TRUE,
    'License terms vary by publisher, check individual article',
    NULL),
('UNKNOWN',     'Unknown or unspecified license',
    FALSE, FALSE, FALSE, TRUE,
    'License not specified',
    NULL)
ON CONFLICT (license_code) DO NOTHING;


-- ── Funder OA Mandates ─────────────────────────────────────────────
-- Which funders require PMC deposit and their policies
CREATE TABLE IF NOT EXISTS funder_oa_policies (
    funder_id           SERIAL          PRIMARY KEY,
    funder_name         TEXT            NOT NULL,
    funder_country      VARCHAR(100),
    requires_pmc        BOOLEAN         DEFAULT FALSE,
    requires_oa         BOOLEAN         DEFAULT FALSE,
    embargo_months      INTEGER,        -- months before must be OA
    policy_url          TEXT,
    notes               TEXT
);

INSERT INTO funder_oa_policies (funder_name, funder_country, requires_pmc, requires_oa, embargo_months, notes) VALUES
('National Institutes of Health (NIH)',
    'United States', TRUE, TRUE, 12,
    'All NIH-funded research must be deposited in PMC within 12 months'),
('European Commission / Horizon Europe',
    'European Union', FALSE, TRUE, 0,
    'Immediate open access required under Horizon Europe. PMC not mandatory but articles often deposited via Europe PMC'),
('European Commission / Horizon 2020',
    'European Union', FALSE, TRUE, 6,
    'OA required within 6 months for STEM, 12 months for SSH'),
('Wellcome Trust',
    'United Kingdom', TRUE, TRUE, 0,
    'Immediate OA required, must be in PMC or Europe PMC'),
('UK Research and Innovation (UKRI)',
    'United Kingdom', FALSE, TRUE, 0,
    'Immediate OA under new UKRI policy from April 2022'),
('Bill & Melinda Gates Foundation',
    'United States', TRUE, TRUE, 0,
    'Immediate OA required, CC-BY license, PMC deposit mandatory'),
('Canadian Institutes of Health Research (CIHR)',
    'Canada', TRUE, TRUE, 12,
    'Must deposit in PMC Canada or PubMed Central within 12 months'),
('National Health and Medical Research Council (NHMRC)',
    'Australia', FALSE, TRUE, 12,
    'OA within 12 months'),
('Deutsche Forschungsgemeinschaft (DFG)',
    'Germany', FALSE, TRUE, 12,
    'Encourages OA, supports publication costs'),
('Agence Nationale de la Recherche (ANR)',
    'France', FALSE, TRUE, 12,
    'OA required under French law (Loi République Numérique)'),
('African Academy of Sciences',
    'Pan-African', FALSE, TRUE, 0,
    'Supports OA via AESA programs')
ON CONFLICT DO NOTHING;


-- ── PMC OA Subsets ─────────────────────────────────────────────────
-- The three OA subsets in PMC
CREATE TABLE IF NOT EXISTS pmc_oa_subsets (
    subset_code         VARCHAR(20)     PRIMARY KEY,
    subset_name         TEXT            NOT NULL,
    description         TEXT,
    allows_text_mining  BOOLEAN,
    allows_bulk_download BOOLEAN,
    typical_licenses    TEXT[]
);

INSERT INTO pmc_oa_subsets VALUES
('comm',    'Commercial Use',
    'Articles available for commercial and non-commercial reuse',
    TRUE, TRUE,
    ARRAY['CC-BY', 'CC-BY-SA', 'CC0']),
('noncomm', 'Non-Commercial Use',
    'Articles available for non-commercial reuse only',
    TRUE, TRUE,
    ARRAY['CC-BY-NC', 'CC-BY-NC-SA', 'CC-BY-NC-ND']),
('other',   'Other/Custom License',
    'Articles with publisher-specific or custom licenses',
    FALSE, FALSE,
    ARRAY['PUBLISHER', 'UNKNOWN'])
ON CONFLICT (subset_code) DO NOTHING;


-- ============================================
-- FUNCTIONS
-- ============================================

-- ── Smart Search: MeSH + Abstract + Full Text combined ─────────────
-- The most powerful search — uses all three layers in priority order
CREATE OR REPLACE FUNCTION pubmed.smart_search(
    user_query TEXT,
    search_language TEXT DEFAULT 'en',
    include_fulltext BOOLEAN DEFAULT TRUE,
    major_topics_only BOOLEAN DEFAULT FALSE,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    journal_iso VARCHAR,
    pub_year SMALLINT,
    has_full_text BOOLEAN,
    match_source TEXT,
    relevance_score REAL
) AS $$
DECLARE
    normalized_query TEXT;
    resolved_ui VARCHAR(20);
    resolved_name TEXT;
BEGIN
    normalized_query := LOWER(unaccent(TRIM(user_query)));

    -- Step 1: Try to resolve through MeSH synonyms/translations
    SELECT s.descriptor_ui, d.descriptor_name_en
    INTO resolved_ui, resolved_name
    FROM pubmed.mesh_synonyms s
    JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = s.descriptor_ui
    WHERE s.synonym_normalized = normalized_query
    LIMIT 1;

    IF resolved_ui IS NULL THEN
        SELECT t.descriptor_ui, d.descriptor_name_en
        INTO resolved_ui, resolved_name
        FROM pubmed.mesh_translations t
        JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = t.descriptor_ui
        WHERE t.translated_norm = normalized_query
        LIMIT 1;
    END IF;

    -- Step 2: Return results combining all sources
    RETURN QUERY

    -- Source A: MeSH match (highest priority)
    SELECT DISTINCT
        p.pmid, p.title, p.journal_iso, p.pub_year,
        (ft.pmid IS NOT NULL) AS has_full_text,
        'MeSH: ' || COALESCE(resolved_name, '') AS match_source,
        3.0::REAL AS relevance_score
    FROM pubmed.publications p
    JOIN pubmed.mesh_terms m ON m.pmid = p.pmid
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
    WHERE resolved_ui IS NOT NULL
      AND m.descriptor_ui = resolved_ui
      AND (NOT major_topics_only OR m.is_major_topic = TRUE)

    UNION ALL

    -- Source B: Abstract text match
    SELECT DISTINCT
        p.pmid, p.title, p.journal_iso, p.pub_year,
        (ft.pmid IS NOT NULL) AS has_full_text,
        'Abstract' AS match_source,
        (2.0 + ts_rank(p.abstract_tsvector,
            websearch_to_tsquery('english', user_query)))::REAL AS relevance_score
    FROM pubmed.publications p
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
    WHERE p.abstract_tsvector @@ websearch_to_tsquery('english', user_query)

    UNION ALL

    -- Source C: Full-text match (finds papers missed by abstract search)
    SELECT DISTINCT
        p.pmid, p.title, p.journal_iso, p.pub_year,
        TRUE AS has_full_text,
        'Full text' AS match_source,
        (1.0 + ts_rank(ft.full_text_tsvector,
            websearch_to_tsquery('english', user_query)))::REAL AS relevance_score
    FROM pubmed.full_texts ft
    JOIN pubmed.publications p ON p.pmid = ft.pmid
    WHERE include_fulltext
      AND ft.full_text_tsvector @@ websearch_to_tsquery('english', user_query)
      AND NOT (p.abstract_tsvector @@ websearch_to_tsquery('english', user_query))

    ORDER BY relevance_score DESC, pub_year DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Section Search: search within specific paper sections ──────────
CREATE OR REPLACE FUNCTION pubmed.search_section(
    search_query TEXT,
    section_name TEXT DEFAULT 'all',  -- intro, methods, results, discussion, conclusion, all
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    pub_year SMALLINT,
    section TEXT,
    snippet TEXT,
    word_count INTEGER
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid,
        p.title,
        p.pub_year,
        section_name AS section,
        ts_headline('english',
            LEFT(CASE section_name
                WHEN 'intro'      THEN ft.section_intro
                WHEN 'methods'    THEN ft.section_methods
                WHEN 'results'    THEN ft.section_results
                WHEN 'discussion' THEN ft.section_discussion
                WHEN 'conclusion' THEN ft.section_conclusion
                ELSE ft.full_text
            END, 5000),
            websearch_to_tsquery('english', search_query),
            'MaxWords=40, MinWords=15, StartSel=**, StopSel=**'
        ) AS snippet,
        ft.word_count
    FROM pubmed.full_texts ft
    JOIN pubmed.publications p ON p.pmid = ft.pmid
    WHERE
        CASE section_name
            WHEN 'intro' THEN
                to_tsvector('english', COALESCE(ft.section_intro, ''))
                @@ websearch_to_tsquery('english', search_query)
            WHEN 'methods' THEN
                to_tsvector('english', COALESCE(ft.section_methods, ''))
                @@ websearch_to_tsquery('english', search_query)
            WHEN 'results' THEN
                to_tsvector('english', COALESCE(ft.section_results, ''))
                @@ websearch_to_tsquery('english', search_query)
            WHEN 'discussion' THEN
                to_tsvector('english', COALESCE(ft.section_discussion, ''))
                @@ websearch_to_tsquery('english', search_query)
            WHEN 'conclusion' THEN
                to_tsvector('english', COALESCE(ft.section_conclusion, ''))
                @@ websearch_to_tsquery('english', search_query)
            ELSE
                ft.full_text_tsvector @@ websearch_to_tsquery('english', search_query)
        END
    ORDER BY p.pub_year DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Coverage Report: what percentage of your data has full text ─────
CREATE OR REPLACE FUNCTION pubmed.fulltext_coverage_report(
    mesh_term TEXT DEFAULT NULL
)
RETURNS TABLE (
    category TEXT,
    total_papers BIGINT,
    has_pmc_id BIGINT,
    has_full_text BIGINT,
    pmc_percentage NUMERIC,
    fulltext_percentage NUMERIC,
    avg_word_count NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        COALESCE(mesh_term, 'All papers') AS category,
        COUNT(*)::BIGINT AS total_papers,
        COUNT(p.pmc_id)::BIGINT AS has_pmc_id,
        COUNT(ft.pmid)::BIGINT AS has_full_text,
        ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS pmc_percentage,
        ROUND(100.0 * COUNT(ft.pmid) / NULLIF(COUNT(*), 0), 1) AS fulltext_percentage,
        ROUND(AVG(ft.word_count)) AS avg_word_count
    FROM pubmed.publications p
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
    LEFT JOIN pubmed.mesh_terms m ON m.pmid = p.pmid
    WHERE (mesh_term IS NULL OR m.descriptor_name ILIKE mesh_term);
END;
$$ LANGUAGE plpgsql;


-- ── Download Priority: which papers to fetch first ─────────────────
-- Prioritizes: highly cited, recent, major topic match, funded research
CREATE OR REPLACE FUNCTION pubmed.pmc_download_priority(
    mesh_filter TEXT DEFAULT NULL,
    max_results INTEGER DEFAULT 500
)
RETURNS TABLE (
    pmid BIGINT,
    pmc_id VARCHAR,
    title TEXT,
    pub_year SMALLINT,
    journal_iso VARCHAR,
    citation_count BIGINT,
    grant_count BIGINT,
    mesh_major_count BIGINT,
    priority_score NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid,
        p.pmc_id,
        p.title,
        p.pub_year,
        p.journal_iso,
        COALESCE(ref_counts.cited, 0)::BIGINT AS citation_count,
        COALESCE(grant_counts.grants, 0)::BIGINT AS grant_count,
        COALESCE(mesh_counts.major_terms, 0)::BIGINT AS mesh_major_count,
        (
            -- Recency bonus (newer papers score higher)
            (p.pub_year - 2000) * 0.5
            -- Citation bonus
            + COALESCE(ref_counts.cited, 0) * 2.0
            -- Funded research bonus
            + COALESCE(grant_counts.grants, 0) * 1.5
            -- Major topic bonus
            + COALESCE(mesh_counts.major_terms, 0) * 1.0
        )::NUMERIC AS priority_score
    FROM pubmed.publications p
    -- Exclude already downloaded
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = p.pmid
    -- Citation count
    LEFT JOIN (
        SELECT r.cited_pmid, COUNT(*) AS cited
        FROM pubmed.article_references r GROUP BY r.cited_pmid
    ) ref_counts ON ref_counts.cited_pmid = p.pmid
    -- Grant count
    LEFT JOIN (
        SELECT g.pmid, COUNT(*) AS grants
        FROM pubmed.grants g GROUP BY g.pmid
    ) grant_counts ON grant_counts.pmid = p.pmid
    -- Major MeSH terms
    LEFT JOIN (
        SELECT m.pmid, COUNT(*) AS major_terms
        FROM pubmed.mesh_terms m WHERE m.is_major_topic = TRUE
        GROUP BY m.pmid
    ) mesh_counts ON mesh_counts.pmid = p.pmid
    -- Optional MeSH filter
    LEFT JOIN pubmed.mesh_terms mf ON mf.pmid = p.pmid
    WHERE p.pmc_id IS NOT NULL
      AND ft.pmid IS NULL  -- not yet downloaded
      AND (mesh_filter IS NULL OR mf.descriptor_name ILIKE mesh_filter)
    ORDER BY priority_score DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Funder Compliance Check: are funded papers in PMC? ──────────────
CREATE OR REPLACE FUNCTION pubmed.funder_compliance_check(
    funder_name_filter TEXT DEFAULT NULL
)
RETURNS TABLE (
    funder TEXT,
    funded_papers BIGINT,
    in_pmc BIGINT,
    has_full_text BIGINT,
    compliance_rate NUMERIC,
    fulltext_rate NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        g.agency AS funder,
        COUNT(DISTINCT g.pmid)::BIGINT AS funded_papers,
        COUNT(DISTINCT g.pmid) FILTER (WHERE p.pmc_id IS NOT NULL)::BIGINT AS in_pmc,
        COUNT(DISTINCT g.pmid) FILTER (WHERE ft.pmid IS NOT NULL)::BIGINT AS has_full_text,
        ROUND(100.0 * COUNT(DISTINCT g.pmid) FILTER (WHERE p.pmc_id IS NOT NULL)
            / NULLIF(COUNT(DISTINCT g.pmid), 0), 1) AS compliance_rate,
        ROUND(100.0 * COUNT(DISTINCT g.pmid) FILTER (WHERE ft.pmid IS NOT NULL)
            / NULLIF(COUNT(DISTINCT g.pmid), 0), 1) AS fulltext_rate
    FROM pubmed.grants g
    JOIN pubmed.publications p ON p.pmid = g.pmid
    LEFT JOIN pubmed.full_texts ft ON ft.pmid = g.pmid
    WHERE (funder_name_filter IS NULL OR g.agency ILIKE '%' || funder_name_filter || '%')
    GROUP BY g.agency
    HAVING COUNT(DISTINCT g.pmid) >= 5
    ORDER BY funded_papers DESC;
END;
$$ LANGUAGE plpgsql;


-- ── License Summary: what can you do with your full texts? ──────────
CREATE OR REPLACE FUNCTION pubmed.license_summary()
RETURNS TABLE (
    license_code VARCHAR,
    license_name TEXT,
    article_count BIGINT,
    allows_text_mining BOOLEAN,
    allows_commercial BOOLEAN
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        lt.license_code,
        lt.license_name,
        COUNT(oa.pmc_id)::BIGINT AS article_count,
        lt.allows_text_mining,
        lt.allows_commercial
    FROM pubmed.pmc_oa_index oa
    JOIN pubmed.pmc_license_types lt ON lt.license_code = oa.license
    GROUP BY lt.license_code, lt.license_name, lt.allows_text_mining, lt.allows_commercial
    ORDER BY article_count DESC;
END;
$$ LANGUAGE plpgsql;


-- ── Quick Stats: one-call database overview ─────────────────────────
CREATE OR REPLACE FUNCTION pubmed.database_overview()
RETURNS TABLE (
    metric TEXT,
    value TEXT
) AS $$
BEGIN
    RETURN QUERY

    SELECT 'Total publications'::TEXT,
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.publications
    UNION ALL
    SELECT 'Total authors',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.authors
    UNION ALL
    SELECT 'Total MeSH terms assigned',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.mesh_terms
    UNION ALL
    SELECT 'Unique MeSH descriptors used',
        TO_CHAR(COUNT(DISTINCT descriptor_ui), 'FM999,999') FROM pubmed.mesh_terms
    UNION ALL
    SELECT 'Total grants recorded',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.grants
    UNION ALL
    SELECT 'Total citation links',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.article_references
    UNION ALL
    SELECT 'Papers with PMC ID',
        TO_CHAR(COUNT(pmc_id), 'FM999,999,999') FROM pubmed.publications
    UNION ALL
    SELECT 'Full texts downloaded',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM pubmed.full_texts
    UNION ALL
    SELECT 'MeSH lookup languages',
        TO_CHAR(COUNT(*), 'FM999') FROM pubmed.mesh_languages WHERE total_terms > 0
    UNION ALL
    SELECT 'MeSH synonyms loaded',
        TO_CHAR(COUNT(*), 'FM999,999') FROM pubmed.mesh_synonyms
    UNION ALL
    SELECT 'Year range',
        MIN(pub_year)::TEXT || ' – ' || MAX(pub_year)::TEXT FROM pubmed.publications
    UNION ALL
    SELECT 'Last updated',
        TO_CHAR(MAX(loaded_at), 'YYYY-MM-DD HH24:MI') FROM pubmed.publications;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON FUNCTION pubmed.smart_search IS 'Search across MeSH + abstracts + full text in any language, returns prioritized results';
COMMENT ON FUNCTION pubmed.search_section IS 'Search within specific paper sections (intro, methods, results, discussion, conclusion)';
COMMENT ON FUNCTION pubmed.fulltext_coverage_report IS 'Report on full-text availability, optionally filtered by MeSH term';
COMMENT ON FUNCTION pubmed.pmc_download_priority IS 'Rank papers by priority for full-text download (citations, recency, funding)';
COMMENT ON FUNCTION pubmed.funder_compliance_check IS 'Check which funders papers are deposited in PMC vs funded total';
COMMENT ON FUNCTION pubmed.license_summary IS 'Overview of licenses across your PMC articles';
COMMENT ON FUNCTION pubmed.database_overview IS 'Quick stats dashboard for the entire database';
COMMENT ON TABLE pmc_license_types IS 'Creative Commons and other license definitions';
COMMENT ON TABLE funder_oa_policies IS 'Funder open access mandate policies';
COMMENT ON TABLE pmc_oa_subsets IS 'PMC Open Access subset classifications';
