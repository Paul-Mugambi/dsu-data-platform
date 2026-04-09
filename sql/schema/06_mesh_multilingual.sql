-- ============================================
-- 06: MeSH Multilingual Lookup System
-- Enables search in any language worldwide
-- ============================================

SET search_path TO pubmed, public;

-- Required extension for accent-insensitive matching
CREATE EXTENSION IF NOT EXISTS unaccent;

-- ── Core MeSH Descriptors ──────────────────────────────────────────
-- The 30,000 official MeSH terms from NLM
CREATE TABLE IF NOT EXISTS mesh_descriptors (
    descriptor_ui       VARCHAR(20)     PRIMARY KEY,
    descriptor_name_en  TEXT            NOT NULL,
    tree_numbers        TEXT[],
    scope_note          TEXT,
    year_introduced     SMALLINT,
    is_active           BOOLEAN         DEFAULT TRUE,
    updated_at          TIMESTAMPTZ     DEFAULT NOW()
);

-- ── Official Translations ──────────────────────────────────────────
-- MeSH terms translated by national libraries worldwide
CREATE TABLE IF NOT EXISTS mesh_translations (
    id                  BIGSERIAL       PRIMARY KEY,
    descriptor_ui       VARCHAR(20)     NOT NULL REFERENCES mesh_descriptors(descriptor_ui),
    language_code       VARCHAR(10)     NOT NULL,
    language_name       VARCHAR(100)    NOT NULL,
    translated_name     TEXT            NOT NULL,
    translated_norm     TEXT            NOT NULL,   -- lowercase, no accents
    source              VARCHAR(100),
    is_preferred        BOOLEAN         DEFAULT TRUE,

    UNIQUE(descriptor_ui, language_code, translated_norm)
);

-- ── Synonyms (Entry Terms) ─────────────────────────────────────────
-- Every way humans refer to a concept, in any language
-- This is the primary lookup table for user searches
CREATE TABLE IF NOT EXISTS mesh_synonyms (
    id                  BIGSERIAL       PRIMARY KEY,
    descriptor_ui       VARCHAR(20)     NOT NULL REFERENCES mesh_descriptors(descriptor_ui),
    synonym             TEXT            NOT NULL,
    synonym_normalized  TEXT            NOT NULL,
    language_code       VARCHAR(10),
    synonym_type        VARCHAR(50)     DEFAULT 'entry_term'
                        CHECK (synonym_type IN (
                            'entry_term',       -- NLM official synonym
                            'common_name',      -- everyday language
                            'abbreviation',     -- AMI, STEMI, IDM
                            'trade_name',       -- brand names
                            'historical',       -- old terminology
                            'regional',         -- regional variation
                            'custom'            -- manually added
                        )),
    source              VARCHAR(100),

    UNIQUE(descriptor_ui, synonym_normalized, language_code)
);

-- ── Supported Languages ────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS mesh_languages (
    language_code       VARCHAR(10)     PRIMARY KEY,
    language_name       VARCHAR(100)    NOT NULL,
    native_name         VARCHAR(100),
    mesh_source         VARCHAR(100),
    total_terms         INTEGER         DEFAULT 0,
    last_updated        DATE
);

-- Seed supported languages
INSERT INTO mesh_languages (language_code, language_name, native_name, mesh_source) VALUES
    ('en', 'English',    'English',     'NLM (U.S. National Library of Medicine)'),
    ('fr', 'French',     'Français',    'INSERM (France)'),
    ('de', 'German',     'Deutsch',     'DIMDI (Germany)'),
    ('es', 'Spanish',    'Español',     'BIREME (Brazil/PAHO)'),
    ('pt', 'Portuguese', 'Português',   'BIREME (Brazil)'),
    ('it', 'Italian',    'Italiano',    'ISS (Italy)'),
    ('nl', 'Dutch',      'Nederlands',  'LUMC (Netherlands)'),
    ('ru', 'Russian',    'Русский',     'NLM Partner'),
    ('zh', 'Chinese',    '中文',         'NLM Partner'),
    ('ja', 'Japanese',   '日本語',       'NLM Partner'),
    ('ar', 'Arabic',     'العربية',     'NLM Partner'),
    ('pl', 'Polish',     'Polski',      'NLM Partner'),
    ('cs', 'Czech',      'Čeština',     'NLM Partner'),
    ('no', 'Norwegian',  'Norsk',       'NLM Partner'),
    ('fi', 'Finnish',    'Suomi',       'NLM Partner'),
    ('sv', 'Swedish',    'Svenska',     'NLM Partner'),
    ('sw', 'Swahili',    'Kiswahili',   'Custom')
ON CONFLICT (language_code) DO NOTHING;


-- ── Indexes for fast lookups ───────────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_syn_normalized ON mesh_synonyms (synonym_normalized);
CREATE INDEX IF NOT EXISTS idx_syn_ui ON mesh_synonyms (descriptor_ui);
CREATE INDEX IF NOT EXISTS idx_syn_lang ON mesh_synonyms (language_code);
CREATE INDEX IF NOT EXISTS idx_trans_norm ON mesh_translations (translated_norm);
CREATE INDEX IF NOT EXISTS idx_trans_ui ON mesh_translations (descriptor_ui);
CREATE INDEX IF NOT EXISTS idx_trans_lang ON mesh_translations (language_code);
CREATE INDEX IF NOT EXISTS idx_desc_name ON mesh_descriptors (descriptor_name_en);
CREATE INDEX IF NOT EXISTS idx_desc_tree ON mesh_descriptors USING GIN (tree_numbers);

-- GIN trigram index for fuzzy/partial matching
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE INDEX IF NOT EXISTS idx_syn_trgm ON mesh_synonyms USING GIN (synonym_normalized gin_trgm_ops);
CREATE INDEX IF NOT EXISTS idx_trans_trgm ON mesh_translations USING GIN (translated_norm gin_trgm_ops);


-- ============================================
-- SEARCH FUNCTIONS
-- ============================================

-- ── Universal Search: any language → PubMed results ────────────────
CREATE OR REPLACE FUNCTION pubmed.universal_search(
    user_query TEXT,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    journal_iso VARCHAR,
    pub_year SMALLINT,
    matched_via TEXT,
    mesh_term_en TEXT
) AS $$
DECLARE
    normalized_query TEXT;
    matched_ui VARCHAR(20);
    matched_name TEXT;
BEGIN
    -- Normalize: lowercase, strip accents
    normalized_query := LOWER(unaccent(TRIM(user_query)));

    -- Step 1: Exact match in synonyms
    SELECT s.descriptor_ui, d.descriptor_name_en
    INTO matched_ui, matched_name
    FROM pubmed.mesh_synonyms s
    JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = s.descriptor_ui
    WHERE s.synonym_normalized = normalized_query
    LIMIT 1;

    -- Step 2: Try translations if no synonym match
    IF matched_ui IS NULL THEN
        SELECT t.descriptor_ui, d.descriptor_name_en
        INTO matched_ui, matched_name
        FROM pubmed.mesh_translations t
        JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = t.descriptor_ui
        WHERE t.translated_norm = normalized_query
        LIMIT 1;
    END IF;

    -- Step 3: Try fuzzy match (catches typos and partial matches)
    IF matched_ui IS NULL THEN
        SELECT s.descriptor_ui, d.descriptor_name_en
        INTO matched_ui, matched_name
        FROM pubmed.mesh_synonyms s
        JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = s.descriptor_ui
        WHERE similarity(s.synonym_normalized, normalized_query) > 0.4
        ORDER BY similarity(s.synonym_normalized, normalized_query) DESC
        LIMIT 1;
    END IF;

    -- Step 4: If MeSH match found, search by descriptor
    IF matched_ui IS NOT NULL THEN
        RETURN QUERY
        SELECT
            p.pmid, p.title, p.journal_iso, p.pub_year,
            'MeSH: ' || matched_name AS matched_via,
            matched_name AS mesh_term_en
        FROM pubmed.publications p
        JOIN pubmed.mesh_terms m ON m.pmid = p.pmid
        WHERE m.descriptor_ui = matched_ui
          AND m.is_major_topic = TRUE
        ORDER BY p.pub_year DESC
        LIMIT max_results;
    ELSE
        -- Step 5: Fallback to full-text search
        RETURN QUERY
        SELECT
            p.pmid, p.title, p.journal_iso, p.pub_year,
            'Full-text search (no MeSH match)' AS matched_via,
            NULL::TEXT AS mesh_term_en
        FROM pubmed.publications p
        WHERE p.abstract_tsvector @@ websearch_to_tsquery('english', user_query)
        ORDER BY p.pub_year DESC
        LIMIT max_results;
    END IF;
END;
$$ LANGUAGE plpgsql;


-- ── Resolve: term in any language → MeSH descriptor ────────────────
-- Useful for debugging or building search interfaces
CREATE OR REPLACE FUNCTION pubmed.resolve_term(
    user_term TEXT
)
RETURNS TABLE (
    descriptor_ui VARCHAR,
    descriptor_name_en TEXT,
    matched_from TEXT,
    matched_language VARCHAR,
    match_type TEXT,
    similarity_score REAL
) AS $$
DECLARE
    normalized TEXT;
BEGIN
    normalized := LOWER(unaccent(TRIM(user_term)));

    RETURN QUERY

    -- Exact synonym matches
    SELECT
        s.descriptor_ui::VARCHAR,
        d.descriptor_name_en,
        s.synonym AS matched_from,
        s.language_code::VARCHAR AS matched_language,
        'synonym_exact'::TEXT AS match_type,
        1.0::REAL AS similarity_score
    FROM pubmed.mesh_synonyms s
    JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = s.descriptor_ui
    WHERE s.synonym_normalized = normalized

    UNION ALL

    -- Exact translation matches
    SELECT
        t.descriptor_ui::VARCHAR,
        d.descriptor_name_en,
        t.translated_name AS matched_from,
        t.language_code::VARCHAR,
        'translation_exact'::TEXT,
        1.0::REAL
    FROM pubmed.mesh_translations t
    JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = t.descriptor_ui
    WHERE t.translated_norm = normalized

    UNION ALL

    -- Fuzzy synonym matches
    SELECT
        s.descriptor_ui::VARCHAR,
        d.descriptor_name_en,
        s.synonym AS matched_from,
        s.language_code::VARCHAR,
        'synonym_fuzzy'::TEXT,
        similarity(s.synonym_normalized, normalized)::REAL
    FROM pubmed.mesh_synonyms s
    JOIN pubmed.mesh_descriptors d ON d.descriptor_ui = s.descriptor_ui
    WHERE similarity(s.synonym_normalized, normalized) > 0.3
      AND s.synonym_normalized != normalized

    ORDER BY similarity_score DESC
    LIMIT 20;
END;
$$ LANGUAGE plpgsql;


-- ── Tree Search: find all children of a MeSH term ──────────────────
CREATE OR REPLACE FUNCTION pubmed.tree_search(
    parent_term TEXT,
    major_only BOOLEAN DEFAULT TRUE,
    max_results INTEGER DEFAULT 500
)
RETURNS TABLE (
    pmid BIGINT,
    title TEXT,
    pub_year SMALLINT,
    mesh_term TEXT,
    tree_level INTEGER
) AS $$
DECLARE
    parent_trees TEXT[];
BEGIN
    -- Get tree numbers for the parent term
    SELECT d.tree_numbers INTO parent_trees
    FROM pubmed.mesh_descriptors d
    WHERE d.descriptor_name_en ILIKE parent_term
       OR d.descriptor_ui = parent_term
    LIMIT 1;

    IF parent_trees IS NULL THEN
        RAISE NOTICE 'Term not found: %', parent_term;
        RETURN;
    END IF;

    RETURN QUERY
    SELECT
        p.pmid, p.title, p.pub_year,
        d.descriptor_name_en AS mesh_term,
        array_length(string_to_array(unnested_tree, '.'), 1) AS tree_level
    FROM pubmed.mesh_descriptors d,
         LATERAL unnest(d.tree_numbers) AS unnested_tree
    JOIN pubmed.mesh_terms m ON m.descriptor_ui = d.descriptor_ui
    JOIN pubmed.publications p ON p.pmid = m.pmid
    WHERE EXISTS (
        SELECT 1 FROM unnest(parent_trees) pt
        WHERE unnested_tree LIKE pt || '%'
    )
    AND (NOT major_only OR m.is_major_topic = TRUE)
    ORDER BY p.pub_year DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


COMMENT ON FUNCTION pubmed.universal_search IS 'Search PubMed in any language — resolves synonyms and translations to MeSH terms';
COMMENT ON FUNCTION pubmed.resolve_term IS 'Debug tool: show how a term in any language maps to MeSH descriptors';
COMMENT ON FUNCTION pubmed.tree_search IS 'Search all publications under a MeSH tree branch';
