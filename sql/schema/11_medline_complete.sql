-- ============================================
-- 11: MEDLINE Lookups, Functions & Triggers
-- Completes the MEDLINE component
-- ============================================

SET search_path TO pubmed, public;


-- ============================================
-- LOOKUP TABLES
-- ============================================

-- ── Journal Reference ──────────────────────────────────────────────
-- NLM maintains a master list of journals indexed in MEDLINE
-- Download: https://ftp.ncbi.nih.gov/pubmed/J_Medline.txt
CREATE TABLE IF NOT EXISTS journal_reference (
    journal_id          SERIAL          PRIMARY KEY,
    journal_title       TEXT            NOT NULL,
    journal_iso         VARCHAR(255),
    issn_print          VARCHAR(20),
    issn_online         VARCHAR(20),
    nlm_id              VARCHAR(20),
    publisher           TEXT,
    country             VARCHAR(100),
    language            VARCHAR(50),
    start_year          SMALLINT,
    end_year            SMALLINT,       -- NULL = still active
    is_active           BOOLEAN         DEFAULT TRUE,
    is_medline_indexed  BOOLEAN         DEFAULT TRUE,
    loaded_at           TIMESTAMPTZ     DEFAULT NOW(),

    UNIQUE(nlm_id)
);

CREATE INDEX IF NOT EXISTS idx_jref_iso ON journal_reference (journal_iso);
CREATE INDEX IF NOT EXISTS idx_jref_issn_p ON journal_reference (issn_print);
CREATE INDEX IF NOT EXISTS idx_jref_issn_o ON journal_reference (issn_online);
CREATE INDEX IF NOT EXISTS idx_jref_title ON journal_reference USING GIN (to_tsvector('english', journal_title));


-- ── Language Codes ─────────────────────────────────────────────────
-- PubMed uses 3-letter language codes
CREATE TABLE IF NOT EXISTS language_codes (
    code                VARCHAR(10)     PRIMARY KEY,
    name_english        VARCHAR(100)    NOT NULL,
    name_native         VARCHAR(100),
    iso_639_1           VARCHAR(5)      -- 2-letter code
);

INSERT INTO language_codes (code, name_english, name_native, iso_639_1) VALUES
    ('eng', 'English', 'English', 'en'),
    ('fre', 'French', 'Français', 'fr'),
    ('ger', 'German', 'Deutsch', 'de'),
    ('spa', 'Spanish', 'Español', 'es'),
    ('por', 'Portuguese', 'Português', 'pt'),
    ('ita', 'Italian', 'Italiano', 'it'),
    ('dut', 'Dutch', 'Nederlands', 'nl'),
    ('rus', 'Russian', 'Русский', 'ru'),
    ('chi', 'Chinese', '中文', 'zh'),
    ('jpn', 'Japanese', '日本語', 'ja'),
    ('kor', 'Korean', '한국어', 'ko'),
    ('ara', 'Arabic', 'العربية', 'ar'),
    ('tur', 'Turkish', 'Türkçe', 'tr'),
    ('pol', 'Polish', 'Polski', 'pl'),
    ('cze', 'Czech', 'Čeština', 'cs'),
    ('dan', 'Danish', 'Dansk', 'da'),
    ('fin', 'Finnish', 'Suomi', 'fi'),
    ('hun', 'Hungarian', 'Magyar', 'hu'),
    ('nor', 'Norwegian', 'Norsk', 'no'),
    ('swe', 'Swedish', 'Svenska', 'sv'),
    ('gre', 'Greek', 'Ελληνικά', 'el'),
    ('heb', 'Hebrew', 'עברית', 'he'),
    ('hin', 'Hindi', 'हिन्दी', 'hi'),
    ('per', 'Persian', 'فارسی', 'fa'),
    ('tha', 'Thai', 'ไทย', 'th'),
    ('ukr', 'Ukrainian', 'Українська', 'uk'),
    ('vie', 'Vietnamese', 'Tiếng Việt', 'vi'),
    ('rum', 'Romanian', 'Română', 'ro'),
    ('bul', 'Bulgarian', 'Български', 'bg'),
    ('hrv', 'Croatian', 'Hrvatski', 'hr'),
    ('srp', 'Serbian', 'Српски', 'sr'),
    ('slo', 'Slovak', 'Slovenčina', 'sk'),
    ('slv', 'Slovenian', 'Slovenščina', 'sl'),
    ('cat', 'Catalan', 'Català', 'ca'),
    ('lat', 'Latin', 'Latina', 'la'),
    ('mul', 'Multiple Languages', NULL, NULL),
    ('und', 'Undetermined', NULL, NULL),
    ('swa', 'Swahili', 'Kiswahili', 'sw'),
    ('afr', 'Afrikaans', 'Afrikaans', 'af')
ON CONFLICT (code) DO NOTHING;


-- ── Country Reference ──────────────────────────────────────────────
-- Standardize country names from journal metadata
CREATE TABLE IF NOT EXISTS country_reference (
    country_name        VARCHAR(100)    PRIMARY KEY,
    iso_alpha2          VARCHAR(5),
    iso_alpha3          VARCHAR(5),
    region              VARCHAR(100),
    sub_region          VARCHAR(100),
    continent           VARCHAR(50)
);

INSERT INTO country_reference (country_name, iso_alpha2, iso_alpha3, region, sub_region, continent) VALUES
    ('United States', 'US', 'USA', 'Americas', 'Northern America', 'North America'),
    ('United Kingdom', 'GB', 'GBR', 'Europe', 'Northern Europe', 'Europe'),
    ('Germany', 'DE', 'DEU', 'Europe', 'Western Europe', 'Europe'),
    ('France', 'FR', 'FRA', 'Europe', 'Western Europe', 'Europe'),
    ('Netherlands', 'NL', 'NLD', 'Europe', 'Western Europe', 'Europe'),
    ('Switzerland', 'CH', 'CHE', 'Europe', 'Western Europe', 'Europe'),
    ('Italy', 'IT', 'ITA', 'Europe', 'Southern Europe', 'Europe'),
    ('Spain', 'ES', 'ESP', 'Europe', 'Southern Europe', 'Europe'),
    ('Japan', 'JP', 'JPN', 'Asia', 'Eastern Asia', 'Asia'),
    ('China', 'CN', 'CHN', 'Asia', 'Eastern Asia', 'Asia'),
    ('India', 'IN', 'IND', 'Asia', 'Southern Asia', 'Asia'),
    ('Australia', 'AU', 'AUS', 'Oceania', 'Australia and NZ', 'Oceania'),
    ('Canada', 'CA', 'CAN', 'Americas', 'Northern America', 'North America'),
    ('Brazil', 'BR', 'BRA', 'Americas', 'South America', 'South America'),
    ('South Korea', 'KR', 'KOR', 'Asia', 'Eastern Asia', 'Asia'),
    ('Sweden', 'SE', 'SWE', 'Europe', 'Northern Europe', 'Europe'),
    ('Denmark', 'DK', 'DNK', 'Europe', 'Northern Europe', 'Europe'),
    ('Norway', 'NO', 'NOR', 'Europe', 'Northern Europe', 'Europe'),
    ('Belgium', 'BE', 'BEL', 'Europe', 'Western Europe', 'Europe'),
    ('Kenya', 'KE', 'KEN', 'Africa', 'Eastern Africa', 'Africa'),
    ('South Africa', 'ZA', 'ZAF', 'Africa', 'Southern Africa', 'Africa'),
    ('Nigeria', 'NG', 'NGA', 'Africa', 'Western Africa', 'Africa'),
    ('Egypt', 'EG', 'EGY', 'Africa', 'Northern Africa', 'Africa'),
    ('Tanzania', 'TZ', 'TZA', 'Africa', 'Eastern Africa', 'Africa'),
    ('Cote d''Ivoire', 'CI', 'CIV', 'Africa', 'Western Africa', 'Africa'),
    ('Senegal', 'SN', 'SEN', 'Africa', 'Western Africa', 'Africa'),
    ('Ghana', 'GH', 'GHA', 'Africa', 'Western Africa', 'Africa'),
    ('Ethiopia', 'ET', 'ETH', 'Africa', 'Eastern Africa', 'Africa')
ON CONFLICT (country_name) DO NOTHING;


-- ── Publication Type Reference ─────────────────────────────────────
CREATE TABLE IF NOT EXISTS publication_type_reference (
    type_ui             VARCHAR(20)     PRIMARY KEY,
    type_name           TEXT            NOT NULL,
    category            VARCHAR(50),    -- research, review, clinical, other
    description         TEXT,
    is_research_article BOOLEAN         DEFAULT FALSE
);

INSERT INTO publication_type_reference (type_ui, type_name, category, is_research_article) VALUES
    ('D016428', 'Journal Article', 'research', TRUE),
    ('D016449', 'Randomized Controlled Trial', 'clinical', TRUE),
    ('D017418', 'Meta-Analysis', 'review', TRUE),
    ('D016454', 'Review', 'review', FALSE),
    ('D000078182', 'Systematic Review', 'review', TRUE),
    ('D016422', 'Letter', 'other', FALSE),
    ('D016420', 'Comment', 'other', FALSE),
    ('D016421', 'Editorial', 'other', FALSE),
    ('D002363', 'Case Reports', 'clinical', TRUE),
    ('D016430', 'Clinical Trial', 'clinical', TRUE),
    ('D016456', 'Historical Article', 'other', FALSE),
    ('D017065', 'Practice Guideline', 'clinical', FALSE),
    ('D064886', 'Dataset', 'research', FALSE),
    ('D000068397', 'Clinical Study', 'clinical', TRUE),
    ('D016448', 'Multicenter Study', 'clinical', TRUE),
    ('D064888', 'Observational Study', 'clinical', TRUE),
    ('D023362', 'Evaluation Study', 'research', TRUE),
    ('D003160', 'Comparative Study', 'research', TRUE),
    ('D000076942', 'Preprint', 'research', TRUE),
    ('D016427', 'Retracted Publication', 'other', FALSE),
    ('D016441', 'Retraction of Publication', 'other', FALSE)
ON CONFLICT (type_ui) DO NOTHING;


-- ── MEDLINE Status Codes ───────────────────────────────────────────
CREATE TABLE IF NOT EXISTS medline_status_codes (
    status_code         VARCHAR(50)     PRIMARY KEY,
    description         TEXT            NOT NULL,
    is_fully_indexed    BOOLEAN         DEFAULT FALSE
);

INSERT INTO medline_status_codes VALUES
    ('MEDLINE',     'Fully indexed with MeSH terms and curated metadata', TRUE),
    ('PubMed-not-MEDLINE', 'In PubMed but not selected for MEDLINE indexing', FALSE),
    ('OLDMEDLINE',  'Historical records from pre-1966', TRUE),
    ('In-Process',  'Being indexed, MeSH terms not yet assigned', FALSE),
    ('In-Data-Review', 'Under data quality review', FALSE),
    ('Publisher',    'Supplied directly by publisher, minimal indexing', FALSE),
    ('Completed',   'Fully processed and indexed', TRUE)
ON CONFLICT (status_code) DO NOTHING;


-- ============================================
-- TRIGGERS
-- ============================================

-- ── Auto-normalize author names ────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_normalize_author_name()
RETURNS TRIGGER AS $$
BEGIN
    -- Trim whitespace
    IF NEW.last_name IS NOT NULL THEN
        NEW.last_name := TRIM(NEW.last_name);
    END IF;
    IF NEW.fore_name IS NOT NULL THEN
        NEW.fore_name := TRIM(NEW.fore_name);
    END IF;
    IF NEW.initials IS NOT NULL THEN
        NEW.initials := UPPER(TRIM(NEW.initials));
    END IF;
    -- Normalize collective names
    IF NEW.collective_name IS NOT NULL THEN
        NEW.collective_name := TRIM(NEW.collective_name);
        NEW.is_collective := TRUE;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_normalize_author
    BEFORE INSERT OR UPDATE ON authors
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_normalize_author_name();


-- ── Validate ISSN format ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.trg_validate_issn()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.journal_issn IS NOT NULL THEN
        NEW.journal_issn := TRIM(NEW.journal_issn);
        -- ISSN format: XXXX-XXXX
        IF NEW.journal_issn !~ '^\d{4}-\d{3}[\dXx]$' THEN
            -- Try to fix common format issues
            NEW.journal_issn := REGEXP_REPLACE(NEW.journal_issn, '[^0-9Xx]', '', 'g');
            IF LENGTH(NEW.journal_issn) = 8 THEN
                NEW.journal_issn := LEFT(NEW.journal_issn, 4) || '-' || RIGHT(NEW.journal_issn, 4);
            ELSE
                -- Can't fix it, set to NULL rather than store garbage
                NEW.journal_issn := NULL;
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_validate_issn
    BEFORE INSERT OR UPDATE OF journal_issn ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_validate_issn();


-- ── Prevent duplicate PMIDs in production ──────────────────────────
-- Extra safety — partitioned table already has PK but this gives a clear error
CREATE OR REPLACE FUNCTION pubmed.trg_check_duplicate_pmid()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF EXISTS (
            SELECT 1 FROM publications
            WHERE pmid = NEW.pmid AND pub_year != NEW.pub_year
        ) THEN
            RAISE WARNING 'PMID % exists with different pub_year (existing vs new: %)',
                NEW.pmid, NEW.pub_year;
        END IF;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_check_dup_pmid
    BEFORE INSERT ON publications
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_check_duplicate_pmid();


-- ── Auto-populate pub_type_list array ──────────────────────────────
-- After publication_types are loaded, update the array on publications
CREATE OR REPLACE FUNCTION pubmed.refresh_pub_type_arrays(target_pmid BIGINT DEFAULT NULL)
RETURNS VOID AS $$
BEGIN
    UPDATE publications p
    SET pub_type_list = sub.types
    FROM (
        SELECT pt.pmid, ARRAY_AGG(pt.type_name ORDER BY pt.type_name) AS types
        FROM publication_types pt
        WHERE (target_pmid IS NULL OR pt.pmid = target_pmid)
        GROUP BY pt.pmid
    ) sub
    WHERE p.pmid = sub.pmid;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- FUNCTIONS
-- ============================================

-- ── Duplicate Detection ────────────────────────────────────────────
-- Find potential duplicate publications (same DOI or very similar titles)
CREATE OR REPLACE FUNCTION pubmed.find_duplicates(
    similarity_threshold REAL DEFAULT 0.8,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid_1 BIGINT,
    title_1 TEXT,
    pmid_2 BIGINT,
    title_2 TEXT,
    match_type TEXT,
    similarity_score REAL
) AS $$
BEGIN
    RETURN QUERY

    -- Exact DOI duplicates
    SELECT
        p1.pmid, p1.title,
        p2.pmid, p2.title,
        'Duplicate DOI'::TEXT,
        1.0::REAL
    FROM publications p1
    JOIN publications p2 ON p1.doi = p2.doi AND p1.pmid < p2.pmid
    WHERE p1.doi IS NOT NULL

    UNION ALL

    -- Similar titles (using trigram similarity)
    SELECT
        p1.pmid, p1.title,
        p2.pmid, p2.title,
        'Similar title'::TEXT,
        similarity(LOWER(p1.title), LOWER(p2.title))::REAL
    FROM publications p1
    JOIN publications p2 ON p1.pmid < p2.pmid
        AND p1.pub_year = p2.pub_year
        AND p1.journal_iso = p2.journal_iso
    WHERE similarity(LOWER(p1.title), LOWER(p2.title)) > similarity_threshold

    ORDER BY similarity_score DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Citation Metrics — H-Index ─────────────────────────────────────
-- Calculate h-index for an author
CREATE OR REPLACE FUNCTION pubmed.calculate_h_index(
    author_last TEXT,
    author_fore TEXT DEFAULT NULL
)
RETURNS TABLE (
    author_name TEXT,
    total_papers BIGINT,
    total_citations BIGINT,
    h_index INTEGER
) AS $$
DECLARE
    h INTEGER := 0;
BEGIN
    -- Get papers sorted by citation count
    CREATE TEMP TABLE _author_papers AS
    SELECT
        a.pmid,
        COALESCE(ref_counts.cited, 0) AS citations,
        ROW_NUMBER() OVER (ORDER BY COALESCE(ref_counts.cited, 0) DESC) AS rank
    FROM authors a
    LEFT JOIN (
        SELECT cited_pmid, COUNT(*) AS cited
        FROM article_references GROUP BY cited_pmid
    ) ref_counts ON ref_counts.cited_pmid = a.pmid
    WHERE a.last_name = author_last
      AND (author_fore IS NULL OR a.fore_name = author_fore);

    -- Calculate h-index: largest h where h papers have >= h citations
    SELECT COALESCE(MAX(rank), 0)::INTEGER INTO h
    FROM _author_papers
    WHERE citations >= rank;

    RETURN QUERY
    SELECT
        author_last || COALESCE(', ' || author_fore, '') AS author_name,
        COUNT(*)::BIGINT AS total_papers,
        SUM(citations)::BIGINT AS total_citations,
        h AS h_index
    FROM _author_papers;

    DROP TABLE IF EXISTS _author_papers;
END;
$$ LANGUAGE plpgsql;


-- ── Co-authorship Network ──────────────────────────────────────────
-- Find co-author connections for a given author
CREATE OR REPLACE FUNCTION pubmed.coauthor_network(
    author_last TEXT,
    author_fore TEXT DEFAULT NULL,
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    coauthor_name TEXT,
    coauthor_orcid VARCHAR,
    shared_papers BIGINT,
    first_collab SMALLINT,
    last_collab SMALLINT,
    shared_journals TEXT[]
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        a2.last_name || ', ' || COALESCE(a2.fore_name, a2.initials) AS coauthor_name,
        a2.orcid AS coauthor_orcid,
        COUNT(DISTINCT a1.pmid)::BIGINT AS shared_papers,
        MIN(p.pub_year) AS first_collab,
        MAX(p.pub_year) AS last_collab,
        ARRAY_AGG(DISTINCT p.journal_iso) AS shared_journals
    FROM authors a1
    JOIN authors a2 ON a2.pmid = a1.pmid AND a2.id != a1.id
    JOIN publications p ON p.pmid = a1.pmid
    WHERE a1.last_name = author_last
      AND (author_fore IS NULL OR a1.fore_name = author_fore)
    GROUP BY a2.last_name, a2.fore_name, a2.initials, a2.orcid
    ORDER BY shared_papers DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Data Validation Report ─────────────────────────────────────────
-- Comprehensive data quality check
CREATE OR REPLACE FUNCTION pubmed.data_validation_report()
RETURNS TABLE (
    check_name TEXT,
    status TEXT,
    count BIGINT,
    details TEXT
) AS $$
BEGIN
    RETURN QUERY

    -- Missing titles
    SELECT 'Missing titles'::TEXT,
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Publications without titles'::TEXT
    FROM publications WHERE title IS NULL

    UNION ALL

    -- Missing abstracts
    SELECT 'Missing abstracts',
        CASE WHEN COUNT(*) * 100.0 / NULLIF((SELECT COUNT(*) FROM publications), 0) < 20
            THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        ROUND(100.0 * COUNT(*) / NULLIF((SELECT COUNT(*) FROM publications), 0), 1)
            || '% of publications'
    FROM publications WHERE abstract IS NULL

    UNION ALL

    -- Invalid pub_year
    SELECT 'Invalid pub_year',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END,
        COUNT(*)::BIGINT,
        'Year is NULL, 0, or > current year + 1'
    FROM publications
    WHERE pub_year IS NULL OR pub_year = 0
       OR pub_year > EXTRACT(YEAR FROM NOW()) + 1

    UNION ALL

    -- Orphan authors (authors without matching publication)
    SELECT 'Orphan authors',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Authors with no matching publication'
    FROM authors a
    WHERE NOT EXISTS (SELECT 1 FROM publications p WHERE p.pmid = a.pmid)

    UNION ALL

    -- Duplicate DOIs
    SELECT 'Duplicate DOIs',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'DOIs assigned to multiple PMIDs'
    FROM (
        SELECT doi FROM publications
        WHERE doi IS NOT NULL
        GROUP BY doi HAVING COUNT(*) > 1
    ) dups

    UNION ALL

    -- Missing MeSH for MEDLINE status
    SELECT 'MEDLINE without MeSH',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'MEDLINE-status articles with no MeSH terms'
    FROM publications p
    WHERE p.medline_status = 'MEDLINE'
      AND NOT EXISTS (SELECT 1 FROM mesh_terms m WHERE m.pmid = p.pmid)

    UNION ALL

    -- Publications with no authors
    SELECT 'No authors',
        CASE WHEN COUNT(*) * 100.0 / NULLIF((SELECT COUNT(*) FROM publications), 0) < 5
            THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Publications with zero authors'
    FROM publications p
    WHERE NOT EXISTS (SELECT 1 FROM authors a WHERE a.pmid = p.pmid)

    UNION ALL

    -- References pointing to non-existent PMIDs
    SELECT 'Broken references',
        'INFO'::TEXT,
        COUNT(*)::BIGINT,
        'Citations to PMIDs not in our database (expected for partial datasets)'
    FROM article_references r
    WHERE NOT EXISTS (SELECT 1 FROM publications p WHERE p.pmid = r.cited_pmid)

    UNION ALL

    -- Staging table leftovers
    SELECT 'Staging residue',
        CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'WARN' END,
        COUNT(*)::BIGINT,
        'Records still in staging tables'
    FROM stg_publications;
END;
$$ LANGUAGE plpgsql;


-- ── Export Helper: Generate CSV-ready output ───────────────────────
CREATE OR REPLACE FUNCTION pubmed.export_articles(
    mesh_filter TEXT DEFAULT NULL,
    year_from SMALLINT DEFAULT NULL,
    year_to SMALLINT DEFAULT NULL,
    max_results INTEGER DEFAULT 10000
)
RETURNS TABLE (
    pmid BIGINT,
    doi VARCHAR,
    title TEXT,
    journal VARCHAR,
    pub_year SMALLINT,
    language VARCHAR,
    first_author TEXT,
    author_count BIGINT,
    mesh_terms TEXT,
    keywords TEXT,
    pub_types TEXT,
    grant_agencies TEXT,
    has_full_text BOOLEAN,
    abstract TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.pmid,
        p.doi,
        p.title,
        p.journal_iso,
        p.pub_year,
        p.language,
        MIN(a.last_name || ', ' || COALESCE(a.fore_name, ''))
            FILTER (WHERE a.author_order = 1) AS first_author,
        COUNT(DISTINCT a.id)::BIGINT AS author_count,
        STRING_AGG(DISTINCT m.descriptor_name, '; ') AS mesh_terms,
        STRING_AGG(DISTINCT k.keyword, '; ') AS keywords,
        STRING_AGG(DISTINCT pt.type_name, '; ') AS pub_types,
        STRING_AGG(DISTINCT g.agency, '; ') AS grant_agencies,
        (p.pmc_id IS NOT NULL) AS has_full_text,
        p.abstract
    FROM publications p
    LEFT JOIN authors a ON a.pmid = p.pmid
    LEFT JOIN mesh_terms m ON m.pmid = p.pmid AND m.is_major_topic = TRUE
    LEFT JOIN keywords k ON k.pmid = p.pmid
    LEFT JOIN publication_types pt ON pt.pmid = p.pmid
    LEFT JOIN grants g ON g.pmid = p.pmid
    WHERE (mesh_filter IS NULL OR EXISTS (
        SELECT 1 FROM mesh_terms mf
        WHERE mf.pmid = p.pmid AND mf.descriptor_name ILIKE mesh_filter
    ))
    AND (year_from IS NULL OR p.pub_year >= year_from)
    AND (year_to IS NULL OR p.pub_year <= year_to)
    GROUP BY p.pmid, p.doi, p.title, p.journal_iso, p.pub_year,
             p.language, p.pmc_id, p.abstract
    ORDER BY p.pub_year DESC, p.pmid
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Geographic Analysis ────────────────────────────────────────────
-- Where is research happening? Based on journal country + author affiliations
CREATE OR REPLACE FUNCTION pubmed.geographic_analysis(
    mesh_filter TEXT DEFAULT NULL,
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    country TEXT,
    region TEXT,
    continent TEXT,
    paper_count BIGINT,
    journal_count BIGINT,
    author_count BIGINT,
    funded_count BIGINT,
    oa_count BIGINT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        cr.country_name,
        cr.sub_region,
        cr.continent,
        COUNT(DISTINCT p.pmid)::BIGINT AS paper_count,
        COUNT(DISTINCT p.journal_iso)::BIGINT AS journal_count,
        COUNT(DISTINCT a.id)::BIGINT AS author_count,
        COUNT(DISTINCT g.pmid)::BIGINT AS funded_count,
        COUNT(DISTINCT p.pmid) FILTER (WHERE p.pmc_id IS NOT NULL)::BIGINT AS oa_count
    FROM publications p
    LEFT JOIN country_reference cr ON cr.country_name = p.country
    LEFT JOIN authors a ON a.pmid = p.pmid
    LEFT JOIN grants g ON g.pmid = p.pmid
    WHERE cr.country_name IS NOT NULL
      AND (mesh_filter IS NULL OR EXISTS (
          SELECT 1 FROM mesh_terms m
          WHERE m.pmid = p.pmid AND m.descriptor_name ILIKE mesh_filter
      ))
    GROUP BY cr.country_name, cr.sub_region, cr.continent
    ORDER BY paper_count DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Research Trends: emerging vs declining topics ──────────────────
CREATE OR REPLACE FUNCTION pubmed.trending_topics(
    years_back INTEGER DEFAULT 5,
    min_count INTEGER DEFAULT 10,
    max_results INTEGER DEFAULT 30
)
RETURNS TABLE (
    mesh_term TEXT,
    recent_count BIGINT,
    previous_count BIGINT,
    growth_rate NUMERIC,
    trend TEXT
) AS $$
DECLARE
    current_year SMALLINT;
    midpoint SMALLINT;
BEGIN
    current_year := EXTRACT(YEAR FROM NOW());
    midpoint := current_year - (years_back / 2);

    RETURN QUERY
    SELECT
        m.descriptor_name,
        COUNT(*) FILTER (WHERE p.pub_year >= midpoint)::BIGINT AS recent_count,
        COUNT(*) FILTER (WHERE p.pub_year < midpoint)::BIGINT AS previous_count,
        ROUND(
            (COUNT(*) FILTER (WHERE p.pub_year >= midpoint)::NUMERIC
             - COUNT(*) FILTER (WHERE p.pub_year < midpoint)::NUMERIC)
            / NULLIF(COUNT(*) FILTER (WHERE p.pub_year < midpoint)::NUMERIC, 0)
            * 100, 1
        ) AS growth_rate,
        CASE
            WHEN COUNT(*) FILTER (WHERE p.pub_year >= midpoint) >
                 COUNT(*) FILTER (WHERE p.pub_year < midpoint) * 1.5
                THEN 'RISING'
            WHEN COUNT(*) FILTER (WHERE p.pub_year >= midpoint) <
                 COUNT(*) FILTER (WHERE p.pub_year < midpoint) * 0.5
                THEN 'DECLINING'
            ELSE 'STABLE'
        END AS trend
    FROM mesh_terms m
    JOIN publications p ON p.pmid = m.pmid
    WHERE m.is_major_topic = TRUE
      AND p.pub_year >= current_year - years_back
    GROUP BY m.descriptor_name
    HAVING COUNT(*) >= min_count
    ORDER BY growth_rate DESC NULLS LAST
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── MEDLINE Indexing Status Report ─────────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.indexing_status_report()
RETURNS TABLE (
    status VARCHAR,
    description TEXT,
    is_fully_indexed BOOLEAN,
    article_count BIGINT,
    percentage NUMERIC,
    has_mesh_pct NUMERIC,
    has_grants_pct NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        COALESCE(p.medline_status, 'Unknown') AS status,
        COALESCE(ms.description, 'Status not recognized') AS description,
        COALESCE(ms.is_fully_indexed, FALSE) AS is_fully_indexed,
        COUNT(*)::BIGINT AS article_count,
        ROUND(100.0 * COUNT(*) / NULLIF(SUM(COUNT(*)) OVER(), 0), 1) AS percentage,
        ROUND(100.0 * COUNT(*) FILTER (WHERE EXISTS (
            SELECT 1 FROM mesh_terms m WHERE m.pmid = p.pmid
        )) / NULLIF(COUNT(*), 0), 1) AS has_mesh_pct,
        ROUND(100.0 * COUNT(*) FILTER (WHERE EXISTS (
            SELECT 1 FROM grants g WHERE g.pmid = p.pmid
        )) / NULLIF(COUNT(*), 0), 1) AS has_grants_pct
    FROM publications p
    LEFT JOIN medline_status_codes ms ON ms.status_code = p.medline_status
    GROUP BY p.medline_status, ms.description, ms.is_fully_indexed
    ORDER BY article_count DESC;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- VIEWS
-- ============================================

-- ── Journal enriched with reference data ───────────────────────────
CREATE OR REPLACE VIEW v_journals_enriched AS
SELECT
    p.journal_iso,
    p.journal_title,
    jr.issn_print,
    jr.issn_online,
    jr.publisher AS journal_publisher,
    jr.country AS journal_country,
    cr.continent,
    cr.region,
    COUNT(DISTINCT p.pmid) AS articles_in_db,
    COUNT(DISTINCT p.pmid) FILTER (WHERE p.medline_status = 'MEDLINE') AS medline_indexed,
    ROUND(100.0 * COUNT(p.pmc_id) / NULLIF(COUNT(*), 0), 1) AS oa_rate
FROM publications p
LEFT JOIN journal_reference jr ON jr.journal_iso = p.journal_iso
LEFT JOIN country_reference cr ON cr.country_name = jr.country
WHERE p.journal_iso IS NOT NULL
GROUP BY p.journal_iso, p.journal_title, jr.issn_print, jr.issn_online,
         jr.publisher, jr.country, cr.continent, cr.region
ORDER BY articles_in_db DESC;


-- ── Research by continent ──────────────────────────────────────────
CREATE OR REPLACE VIEW v_research_by_continent AS
SELECT
    cr.continent,
    COUNT(DISTINCT p.pmid) AS papers,
    COUNT(DISTINCT p.journal_iso) AS journals,
    COUNT(DISTINCT cr.country_name) AS countries,
    ROUND(100.0 * COUNT(DISTINCT p.pmid)
        / NULLIF(SUM(COUNT(DISTINCT p.pmid)) OVER(), 0), 1) AS world_share_pct
FROM publications p
LEFT JOIN country_reference cr ON cr.country_name = p.country
WHERE cr.continent IS NOT NULL
GROUP BY cr.continent
ORDER BY papers DESC;


-- ── Publication type breakdown with categories ─────────────────────
CREATE OR REPLACE VIEW v_pub_types_enriched AS
SELECT
    pt.type_name,
    ptr.category,
    ptr.is_research_article,
    COUNT(DISTINCT pt.pmid) AS article_count,
    MIN(p.pub_year) AS first_year,
    MAX(p.pub_year) AS last_year,
    ROUND(100.0 * COUNT(DISTINCT pt.pmid)
        / NULLIF((SELECT COUNT(*) FROM publications), 0), 1) AS pct_of_total
FROM publication_types pt
JOIN publications p ON p.pmid = pt.pmid
LEFT JOIN publication_type_reference ptr ON ptr.type_ui = pt.type_ui
GROUP BY pt.type_name, ptr.category, ptr.is_research_article
ORDER BY article_count DESC;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON TABLE journal_reference IS 'NLM master journal list for MEDLINE-indexed journals';
COMMENT ON TABLE language_codes IS 'PubMed 3-letter language code reference';
COMMENT ON TABLE country_reference IS 'Country name standardization with regions and continents';
COMMENT ON TABLE publication_type_reference IS 'Publication type classification with categories';
COMMENT ON TABLE medline_status_codes IS 'MEDLINE indexing status definitions';
COMMENT ON FUNCTION pubmed.find_duplicates IS 'Detect duplicate publications by DOI or title similarity';
COMMENT ON FUNCTION pubmed.calculate_h_index IS 'Calculate h-index for a given author';
COMMENT ON FUNCTION pubmed.coauthor_network IS 'Map co-authorship connections for an author';
COMMENT ON FUNCTION pubmed.data_validation_report IS 'Comprehensive data quality and integrity check';
COMMENT ON FUNCTION pubmed.export_articles IS 'Export articles with all metadata in flat format for CSV/Excel';
COMMENT ON FUNCTION pubmed.geographic_analysis IS 'Geographic distribution of research output';
COMMENT ON FUNCTION pubmed.trending_topics IS 'Identify rising and declining MeSH topics';
COMMENT ON FUNCTION pubmed.indexing_status_report IS 'MEDLINE indexing coverage and completeness';
