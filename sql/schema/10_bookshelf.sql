-- ============================================
-- 10: NCBI Bookshelf Component
-- Books, chapters, reports & databases
-- Completes all 3 PubMed data sources:
--   1. MEDLINE (metadata)    ✓
--   2. PMC (full text)       ✓
--   3. Bookshelf (books)     ✓
-- ============================================

SET search_path TO pubmed, public;


-- ============================================
-- TABLES
-- ============================================

-- ── Books (parent records) ─────────────────────────────────────────
CREATE TABLE IF NOT EXISTS books (
    book_id             VARCHAR(50)     PRIMARY KEY,  -- NCBI Bookshelf ID (NBKxxxxxx)
    pmid                BIGINT,                       -- some books have PMIDs
    title               TEXT            NOT NULL,
    subtitle            TEXT,
    edition             VARCHAR(50),
    publisher           TEXT,
    publisher_location  TEXT,
    pub_year            SMALLINT,
    pub_date            DATE,
    isbn                VARCHAR(30),
    language            VARCHAR(10)     DEFAULT 'eng',
    copyright           TEXT,
    
    -- Classification
    book_type           VARCHAR(50)     DEFAULT 'book'
                        CHECK (book_type IN (
                            'book',             -- standard textbook or monograph
                            'report',           -- research report, policy report
                            'database',         -- curated database documentation
                            'guideline',        -- clinical practice guideline
                            'review',           -- systematic review collection
                            'reference',        -- reference material
                            'proceedings',      -- conference proceedings
                            'other'
                        )),
    
    -- Content
    abstract            TEXT,
    abstract_tsvector   TSVECTOR,
    total_chapters      INTEGER         DEFAULT 0,
    
    -- Source tracking
    bookshelf_url       TEXT,
    source              VARCHAR(20)     DEFAULT 'bookshelf_api',
    loaded_at           TIMESTAMPTZ     DEFAULT NOW(),
    updated_at          TIMESTAMPTZ     DEFAULT NOW()
);


-- ── Book Chapters / Sections ───────────────────────────────────────
CREATE TABLE IF NOT EXISTS book_chapters (
    chapter_id          VARCHAR(50)     PRIMARY KEY,  -- NBKxxxxxx for chapter
    book_id             VARCHAR(50)     NOT NULL REFERENCES books(book_id) ON DELETE CASCADE,
    pmid                BIGINT,                       -- some chapters have PMIDs
    title               TEXT            NOT NULL,
    chapter_number      VARCHAR(20),
    chapter_order       INTEGER,
    
    -- Content
    abstract            TEXT,
    full_text           TEXT,
    full_text_tsvector  TSVECTOR,
    word_count          INTEGER,
    
    -- Metadata
    pub_date            DATE,
    doi                 VARCHAR(255),
    figures_count       INTEGER         DEFAULT 0,
    tables_count        INTEGER         DEFAULT 0,
    
    loaded_at           TIMESTAMPTZ     DEFAULT NOW()
);


-- ── Book Authors ───────────────────────────────────────────────────
-- Separate from article authors — books have editors, chapter authors
CREATE TABLE IF NOT EXISTS book_authors (
    id                  BIGSERIAL       PRIMARY KEY,
    book_id             VARCHAR(50)     REFERENCES books(book_id) ON DELETE CASCADE,
    chapter_id          VARCHAR(50)     REFERENCES book_chapters(chapter_id) ON DELETE CASCADE,
    last_name           VARCHAR(255),
    fore_name           VARCHAR(255),
    initials            VARCHAR(20),
    role                VARCHAR(50)     DEFAULT 'author'
                        CHECK (role IN ('author', 'editor', 'translator', 'contributor', 'illustrator')),
    author_order        SMALLINT,
    affiliation         TEXT,

    -- Must belong to either a book or a chapter (or both)
    CHECK (book_id IS NOT NULL OR chapter_id IS NOT NULL)
);


-- ── Book MeSH Terms ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS book_mesh_terms (
    id                  BIGSERIAL       PRIMARY KEY,
    book_id             VARCHAR(50)     REFERENCES books(book_id) ON DELETE CASCADE,
    chapter_id          VARCHAR(50)     REFERENCES book_chapters(chapter_id) ON DELETE CASCADE,
    descriptor_ui       VARCHAR(20),
    descriptor_name     TEXT            NOT NULL,
    qualifier_ui        VARCHAR(20),
    qualifier_name      TEXT,
    is_major_topic      BOOLEAN         DEFAULT FALSE,

    CHECK (book_id IS NOT NULL OR chapter_id IS NOT NULL)
);


-- ── Book References ────────────────────────────────────────────────
-- Links between books/chapters and journal articles
CREATE TABLE IF NOT EXISTS book_references (
    id                  BIGSERIAL       PRIMARY KEY,
    book_id             VARCHAR(50),
    chapter_id          VARCHAR(50),
    cited_pmid          BIGINT,         -- references to journal articles
    cited_book_id       VARCHAR(50),    -- references to other books
    citation_text       TEXT,           -- raw citation string

    CHECK (book_id IS NOT NULL OR chapter_id IS NOT NULL)
);


-- ── Bookshelf Collections ──────────────────────────────────────────
-- Books are organized into collections on Bookshelf
CREATE TABLE IF NOT EXISTS bookshelf_collections (
    collection_id       VARCHAR(50)     PRIMARY KEY,
    collection_name     TEXT            NOT NULL,
    description         TEXT,
    book_count          INTEGER         DEFAULT 0,
    url                 TEXT,
    loaded_at           TIMESTAMPTZ     DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS book_collection_map (
    book_id             VARCHAR(50)     NOT NULL REFERENCES books(book_id),
    collection_id       VARCHAR(50)     NOT NULL REFERENCES bookshelf_collections(collection_id),
    PRIMARY KEY (book_id, collection_id)
);


-- ============================================
-- TRIGGERS
-- ============================================

-- Auto-update tsvector on books
CREATE OR REPLACE FUNCTION pubmed.trg_book_tsvector()
RETURNS TRIGGER AS $$
BEGIN
    NEW.abstract_tsvector := to_tsvector('english',
        COALESCE(NEW.title, '') || ' ' ||
        COALESCE(NEW.subtitle, '') || ' ' ||
        COALESCE(NEW.abstract, '')
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_book_tsvector
    BEFORE INSERT OR UPDATE OF title, subtitle, abstract ON books
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_book_tsvector();


-- Auto-update tsvector and word count on chapters
CREATE OR REPLACE FUNCTION pubmed.trg_chapter_tsvector()
RETURNS TRIGGER AS $$
BEGIN
    NEW.full_text_tsvector := to_tsvector('english',
        COALESCE(NEW.title, '') || ' ' ||
        COALESCE(NEW.full_text, '')
    );
    NEW.word_count := array_length(
        string_to_array(COALESCE(NEW.full_text, ''), ' '), 1
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_chapter_tsvector
    BEFORE INSERT OR UPDATE OF title, full_text ON book_chapters
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_chapter_tsvector();


-- Auto-update chapter count on books
CREATE OR REPLACE FUNCTION pubmed.trg_update_chapter_count()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE books SET total_chapters = total_chapters + 1
        WHERE book_id = NEW.book_id;
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE books SET total_chapters = total_chapters - 1
        WHERE book_id = OLD.book_id;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_chapter_count
    AFTER INSERT OR DELETE ON book_chapters
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_update_chapter_count();


-- Auto-update timestamp on book changes
CREATE TRIGGER trg_book_updated
    BEFORE UPDATE ON books
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_set_updated_at();


-- Audit trail for books
CREATE OR REPLACE FUNCTION pubmed.trg_audit_books()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, new_values)
        VALUES ('books', 'INSERT', NEW.book_id,
            jsonb_build_object('book_id', NEW.book_id, 'title', LEFT(NEW.title, 200)));
    ELSIF TG_OP = 'DELETE' THEN
        INSERT INTO pubmed.audit_log (table_name, operation, record_id, old_values)
        VALUES ('books', 'DELETE', OLD.book_id,
            jsonb_build_object('book_id', OLD.book_id, 'title', OLD.title));
    END IF;
    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_audit_books
    AFTER INSERT OR DELETE ON books
    FOR EACH ROW
    EXECUTE FUNCTION pubmed.trg_audit_books();


-- ============================================
-- INDEXES
-- ============================================

CREATE INDEX IF NOT EXISTS idx_book_pmid ON books (pmid) WHERE pmid IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_book_year ON books (pub_year);
CREATE INDEX IF NOT EXISTS idx_book_type ON books (book_type);
CREATE INDEX IF NOT EXISTS idx_book_isbn ON books (isbn) WHERE isbn IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_book_fulltext ON books USING GIN (abstract_tsvector);

CREATE INDEX IF NOT EXISTS idx_chap_book ON book_chapters (book_id);
CREATE INDEX IF NOT EXISTS idx_chap_pmid ON book_chapters (pmid) WHERE pmid IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_chap_fulltext ON book_chapters USING GIN (full_text_tsvector);

CREATE INDEX IF NOT EXISTS idx_bauth_book ON book_authors (book_id);
CREATE INDEX IF NOT EXISTS idx_bauth_chap ON book_authors (chapter_id);
CREATE INDEX IF NOT EXISTS idx_bauth_name ON book_authors (last_name, fore_name);
CREATE INDEX IF NOT EXISTS idx_bauth_role ON book_authors (role);

CREATE INDEX IF NOT EXISTS idx_bmesh_book ON book_mesh_terms (book_id);
CREATE INDEX IF NOT EXISTS idx_bmesh_chap ON book_mesh_terms (chapter_id);
CREATE INDEX IF NOT EXISTS idx_bmesh_desc ON book_mesh_terms (descriptor_ui);

CREATE INDEX IF NOT EXISTS idx_bref_book ON book_references (book_id);
CREATE INDEX IF NOT EXISTS idx_bref_chap ON book_references (chapter_id);
CREATE INDEX IF NOT EXISTS idx_bref_pmid ON book_references (cited_pmid) WHERE cited_pmid IS NOT NULL;


-- ============================================
-- FUNCTIONS
-- ============================================

-- ── Search across books and chapters ───────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.search_books(
    search_query TEXT,
    max_results INTEGER DEFAULT 50
)
RETURNS TABLE (
    book_id VARCHAR,
    book_title TEXT,
    chapter_id VARCHAR,
    chapter_title TEXT,
    book_type VARCHAR,
    pub_year SMALLINT,
    publisher TEXT,
    match_source TEXT,
    relevance REAL
) AS $$
BEGIN
    RETURN QUERY

    -- Match in book titles/abstracts
    SELECT
        b.book_id, b.title, NULL::VARCHAR, NULL::TEXT,
        b.book_type, b.pub_year, b.publisher,
        'Book'::TEXT AS match_source,
        ts_rank(b.abstract_tsvector, websearch_to_tsquery('english', search_query)) AS relevance
    FROM books b
    WHERE b.abstract_tsvector @@ websearch_to_tsquery('english', search_query)

    UNION ALL

    -- Match in chapter content
    SELECT
        b.book_id, b.title, c.chapter_id, c.title,
        b.book_type, b.pub_year, b.publisher,
        'Chapter'::TEXT,
        ts_rank(c.full_text_tsvector, websearch_to_tsquery('english', search_query))
    FROM book_chapters c
    JOIN books b ON b.book_id = c.book_id
    WHERE c.full_text_tsvector @@ websearch_to_tsquery('english', search_query)

    ORDER BY relevance DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Cross-reference: find journal articles cited by books ──────────
CREATE OR REPLACE FUNCTION pubmed.book_article_crossref(
    input_book_id VARCHAR DEFAULT NULL,
    input_mesh_term TEXT DEFAULT NULL,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    book_title TEXT,
    chapter_title TEXT,
    cited_pmid BIGINT,
    article_title TEXT,
    article_journal VARCHAR,
    article_year SMALLINT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        b.title AS book_title,
        c.title AS chapter_title,
        br.cited_pmid,
        p.title AS article_title,
        p.journal_iso AS article_journal,
        p.pub_year AS article_year
    FROM book_references br
    LEFT JOIN books b ON b.book_id = br.book_id
    LEFT JOIN book_chapters c ON c.chapter_id = br.chapter_id
    JOIN publications p ON p.pmid = br.cited_pmid
    WHERE br.cited_pmid IS NOT NULL
      AND (input_book_id IS NULL OR br.book_id = input_book_id 
           OR c.book_id = input_book_id)
      AND (input_mesh_term IS NULL OR EXISTS (
          SELECT 1 FROM book_mesh_terms bm
          WHERE (bm.book_id = br.book_id OR bm.chapter_id = br.chapter_id)
            AND bm.descriptor_name ILIKE input_mesh_term
      ))
    ORDER BY p.pub_year DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ── Unified search: articles + books + full text ───────────────────
-- The master search function across ALL three PubMed components
CREATE OR REPLACE FUNCTION pubmed.search_all(
    user_query TEXT,
    max_results INTEGER DEFAULT 100
)
RETURNS TABLE (
    source_type TEXT,       -- 'article', 'book', 'chapter', 'fulltext'
    record_id TEXT,         -- pmid or book_id
    title TEXT,
    parent_title TEXT,      -- book title for chapters, NULL for articles
    pub_year SMALLINT,
    publisher_or_journal TEXT,
    has_full_text BOOLEAN,
    match_source TEXT,
    relevance REAL
) AS $$
DECLARE
    normalized_query TEXT;
    resolved_ui VARCHAR(20);
BEGIN
    normalized_query := LOWER(unaccent(TRIM(user_query)));

    -- Try MeSH resolution first
    SELECT s.descriptor_ui INTO resolved_ui
    FROM pubmed.mesh_synonyms s
    WHERE s.synonym_normalized = normalized_query
    LIMIT 1;

    IF resolved_ui IS NULL THEN
        SELECT t.descriptor_ui INTO resolved_ui
        FROM pubmed.mesh_translations t
        WHERE t.translated_norm = normalized_query
        LIMIT 1;
    END IF;

    RETURN QUERY

    -- Source 1: Journal articles via MeSH
    SELECT
        'article'::TEXT, p.pmid::TEXT, p.title, NULL::TEXT,
        p.pub_year, p.journal_iso::TEXT,
        (p.pmc_id IS NOT NULL)::BOOLEAN,
        'MeSH'::TEXT,
        3.0::REAL
    FROM publications p
    JOIN mesh_terms m ON m.pmid = p.pmid
    WHERE resolved_ui IS NOT NULL
      AND m.descriptor_ui = resolved_ui
      AND m.is_major_topic = TRUE

    UNION ALL

    -- Source 2: Journal articles via abstract search
    SELECT
        'article'::TEXT, p.pmid::TEXT, p.title, NULL::TEXT,
        p.pub_year, p.journal_iso::TEXT,
        (p.pmc_id IS NOT NULL)::BOOLEAN,
        'Abstract'::TEXT,
        (2.0 + ts_rank(p.abstract_tsvector,
            websearch_to_tsquery('english', user_query)))::REAL
    FROM publications p
    WHERE p.abstract_tsvector @@ websearch_to_tsquery('english', user_query)

    UNION ALL

    -- Source 3: Full-text articles (PMC)
    SELECT
        'fulltext'::TEXT, ft.pmid::TEXT, p.title, NULL::TEXT,
        p.pub_year, p.journal_iso::TEXT,
        TRUE,
        'Full text'::TEXT,
        (1.0 + ts_rank(ft.full_text_tsvector,
            websearch_to_tsquery('english', user_query)))::REAL
    FROM full_texts ft
    JOIN publications p ON p.pmid = ft.pmid
    WHERE ft.full_text_tsvector @@ websearch_to_tsquery('english', user_query)
      AND NOT (p.abstract_tsvector @@ websearch_to_tsquery('english', user_query))

    UNION ALL

    -- Source 4: Books
    SELECT
        'book'::TEXT, b.book_id::TEXT, b.title, NULL::TEXT,
        b.pub_year, b.publisher::TEXT,
        TRUE,
        'Book'::TEXT,
        ts_rank(b.abstract_tsvector,
            websearch_to_tsquery('english', user_query))::REAL
    FROM books b
    WHERE b.abstract_tsvector @@ websearch_to_tsquery('english', user_query)

    UNION ALL

    -- Source 5: Book chapters
    SELECT
        'chapter'::TEXT, c.chapter_id::TEXT, c.title, b.title,
        b.pub_year, b.publisher::TEXT,
        TRUE,
        'Chapter'::TEXT,
        ts_rank(c.full_text_tsvector,
            websearch_to_tsquery('english', user_query))::REAL
    FROM book_chapters c
    JOIN books b ON b.book_id = c.book_id
    WHERE c.full_text_tsvector @@ websearch_to_tsquery('english', user_query)

    UNION ALL

    -- Source 6: Books via MeSH
    SELECT
        'book'::TEXT, b.book_id::TEXT, b.title, NULL::TEXT,
        b.pub_year, b.publisher::TEXT,
        TRUE,
        'Book MeSH'::TEXT,
        2.5::REAL
    FROM books b
    JOIN book_mesh_terms bm ON bm.book_id = b.book_id
    WHERE resolved_ui IS NOT NULL
      AND bm.descriptor_ui = resolved_ui

    ORDER BY relevance DESC
    LIMIT max_results;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- VIEWS
-- ============================================

-- ── Bookshelf Dashboard ────────────────────────────────────────────
CREATE OR REPLACE VIEW v_bookshelf_dashboard AS
SELECT
    (SELECT COUNT(*) FROM books) AS total_books,
    (SELECT COUNT(*) FROM book_chapters) AS total_chapters,
    (SELECT COUNT(*) FROM book_authors WHERE role = 'author') AS total_authors,
    (SELECT COUNT(*) FROM book_authors WHERE role = 'editor') AS total_editors,
    (SELECT COUNT(*) FROM book_mesh_terms) AS total_mesh_terms,
    (SELECT COUNT(*) FROM book_references WHERE cited_pmid IS NOT NULL) AS crossrefs_to_articles,
    (SELECT SUM(word_count) FROM book_chapters WHERE word_count IS NOT NULL) AS total_words,
    (SELECT MIN(pub_year) FROM books) AS earliest_year,
    (SELECT MAX(pub_year) FROM books) AS latest_year;


-- ── Books by Type ──────────────────────────────────────────────────
CREATE OR REPLACE VIEW v_books_by_type AS
SELECT
    b.book_type,
    COUNT(*) AS book_count,
    SUM(b.total_chapters) AS total_chapters,
    ROUND(AVG(b.total_chapters), 1) AS avg_chapters,
    MIN(b.pub_year) AS first_year,
    MAX(b.pub_year) AS last_year,
    COUNT(DISTINCT ba.id) FILTER (WHERE ba.role = 'editor') AS unique_editors
FROM books b
LEFT JOIN book_authors ba ON ba.book_id = b.book_id
GROUP BY b.book_type
ORDER BY book_count DESC;


-- ── Top Publishers ─────────────────────────────────────────────────
CREATE OR REPLACE VIEW v_top_publishers AS
SELECT
    b.publisher,
    COUNT(*) AS book_count,
    SUM(b.total_chapters) AS total_chapters,
    MIN(b.pub_year) AS first_year,
    MAX(b.pub_year) AS last_year,
    ARRAY_AGG(DISTINCT b.book_type) AS types_published
FROM books b
WHERE b.publisher IS NOT NULL
GROUP BY b.publisher
ORDER BY book_count DESC;


-- ── Books with most cross-references to articles ───────────────────
CREATE OR REPLACE VIEW v_book_crossref_summary AS
SELECT
    b.book_id,
    b.title,
    b.book_type,
    b.pub_year,
    b.publisher,
    b.total_chapters,
    COUNT(DISTINCT br.cited_pmid) AS articles_referenced,
    COUNT(DISTINCT p.journal_iso) AS journals_referenced
FROM books b
LEFT JOIN book_references br ON br.book_id = b.book_id
LEFT JOIN publications p ON p.pmid = br.cited_pmid
GROUP BY b.book_id, b.title, b.book_type, b.pub_year, b.publisher, b.total_chapters
ORDER BY articles_referenced DESC;


-- ── Guidelines and Reports (policy-relevant) ───────────────────────
CREATE OR REPLACE VIEW v_guidelines_reports AS
SELECT
    b.book_id,
    b.title,
    b.subtitle,
    b.book_type,
    b.publisher,
    b.pub_year,
    b.total_chapters,
    STRING_AGG(DISTINCT bm.descriptor_name, ', ' ORDER BY bm.descriptor_name) AS mesh_topics,
    'https://www.ncbi.nlm.nih.gov/books/' || b.book_id || '/' AS read_online
FROM books b
LEFT JOIN book_mesh_terms bm ON bm.book_id = b.book_id AND bm.is_major_topic = TRUE
WHERE b.book_type IN ('guideline', 'report', 'review')
GROUP BY b.book_id, b.title, b.subtitle, b.book_type, b.publisher, b.pub_year, b.total_chapters
ORDER BY b.pub_year DESC;


-- ── Complete PubMed Source Coverage ────────────────────────────────
-- Shows all three components in one view
CREATE OR REPLACE VIEW v_pubmed_complete_coverage AS
SELECT
    'MEDLINE' AS source,
    'Journal article metadata' AS description,
    (SELECT COUNT(*) FROM publications) AS record_count,
    (SELECT MIN(pub_year) FROM publications) AS from_year,
    (SELECT MAX(pub_year) FROM publications) AS to_year,
    'Loaded' AS status

UNION ALL

SELECT
    'PMC (available)',
    'Articles with PMC full text available',
    (SELECT COUNT(pmc_id) FROM publications WHERE pmc_id IS NOT NULL),
    (SELECT MIN(pub_year) FROM publications WHERE pmc_id IS NOT NULL),
    (SELECT MAX(pub_year) FROM publications WHERE pmc_id IS NOT NULL),
    'Identified'

UNION ALL

SELECT
    'PMC (downloaded)',
    'Full texts actually downloaded and parsed',
    (SELECT COUNT(*) FROM full_texts),
    (SELECT MIN(p.pub_year) FROM full_texts ft JOIN publications p ON p.pmid = ft.pmid),
    (SELECT MAX(p.pub_year) FROM full_texts ft JOIN publications p ON p.pmid = ft.pmid),
    'Loaded'

UNION ALL

SELECT
    'Bookshelf',
    'Books, reports, guidelines, databases',
    (SELECT COUNT(*) FROM books),
    (SELECT MIN(pub_year) FROM books),
    (SELECT MAX(pub_year) FROM books),
    'Loaded'

UNION ALL

SELECT
    'Bookshelf Chapters',
    'Individual chapters with full text',
    (SELECT COUNT(*) FROM book_chapters),
    (SELECT MIN(b.pub_year) FROM book_chapters c JOIN books b ON b.book_id = c.book_id),
    (SELECT MAX(b.pub_year) FROM book_chapters c JOIN books b ON b.book_id = c.book_id),
    'Loaded'

UNION ALL

SELECT
    'MeSH Multilingual',
    'Search terms across all languages',
    (SELECT COUNT(*) FROM mesh_synonyms),
    NULL, NULL,
    (SELECT COUNT(DISTINCT language_code)::TEXT || ' languages' FROM mesh_synonyms WHERE language_code IS NOT NULL);


-- ── Updated Pipeline Health (add Bookshelf) ────────────────────────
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

SELECT 'Load Batches',
    COUNT(*),
    COUNT(*) FILTER (WHERE status = 'loaded'),
    COUNT(*) FILTER (WHERE status = 'failed'),
    COUNT(*) FILTER (WHERE status IN ('staging', 'loading')),
    MAX(completed_at)
FROM load_batches

UNION ALL

SELECT 'PMC Downloads',
    COUNT(*),
    COUNT(*) FILTER (WHERE status = 'parsed'),
    COUNT(*) FILTER (WHERE status = 'failed'),
    COUNT(*) FILTER (WHERE status = 'downloaded'),
    MAX(attempted_at)
FROM pmc_download_log

UNION ALL

SELECT 'Bookshelf',
    (SELECT COUNT(*) FROM books),
    (SELECT COUNT(*) FROM books),
    0::BIGINT,
    0::BIGINT,
    (SELECT MAX(loaded_at) FROM books);


-- ── Updated Database Overview Function ─────────────────────────────
CREATE OR REPLACE FUNCTION pubmed.database_overview()
RETURNS TABLE (metric TEXT, value TEXT) AS $$
BEGIN
    RETURN QUERY

    SELECT '── MEDLINE ──'::TEXT, ''::TEXT
    UNION ALL
    SELECT 'Publications',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM publications
    UNION ALL
    SELECT 'Authors',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM authors
    UNION ALL
    SELECT 'MeSH terms assigned',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM mesh_terms
    UNION ALL
    SELECT 'Grants recorded',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM grants
    UNION ALL
    SELECT 'Citation links',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM article_references

    UNION ALL
    SELECT '── PMC ──', ''
    UNION ALL
    SELECT 'Papers with PMC ID',
        TO_CHAR(COUNT(pmc_id), 'FM999,999,999') FROM publications
    UNION ALL
    SELECT 'Full texts downloaded',
        TO_CHAR(COUNT(*), 'FM999,999,999') FROM full_texts
    UNION ALL
    SELECT 'Total words in full texts',
        TO_CHAR(COALESCE(SUM(word_count), 0), 'FM999,999,999') FROM full_texts

    UNION ALL
    SELECT '── BOOKSHELF ──', ''
    UNION ALL
    SELECT 'Books / reports',
        TO_CHAR(COUNT(*), 'FM999,999') FROM books
    UNION ALL
    SELECT 'Chapters',
        TO_CHAR(COUNT(*), 'FM999,999') FROM book_chapters
    UNION ALL
    SELECT 'Book authors & editors',
        TO_CHAR(COUNT(*), 'FM999,999') FROM book_authors
    UNION ALL
    SELECT 'Cross-references to articles',
        TO_CHAR(COUNT(*), 'FM999,999') FROM book_references WHERE cited_pmid IS NOT NULL

    UNION ALL
    SELECT '── MULTILINGUAL ──', ''
    UNION ALL
    SELECT 'MeSH synonyms loaded',
        TO_CHAR(COUNT(*), 'FM999,999') FROM mesh_synonyms
    UNION ALL
    SELECT 'Languages supported',
        TO_CHAR(COUNT(DISTINCT language_code), 'FM999')
        FROM mesh_synonyms WHERE language_code IS NOT NULL

    UNION ALL
    SELECT '── COVERAGE ──', ''
    UNION ALL
    SELECT 'Year range',
        MIN(pub_year)::TEXT || ' – ' || MAX(pub_year)::TEXT FROM publications
    UNION ALL
    SELECT 'Last updated',
        TO_CHAR(MAX(loaded_at), 'YYYY-MM-DD HH24:MI') FROM publications;
END;
$$ LANGUAGE plpgsql;


-- ============================================
-- COMMENTS
-- ============================================
COMMENT ON TABLE books IS 'NCBI Bookshelf — books, reports, guidelines, databases';
COMMENT ON TABLE book_chapters IS 'Individual chapters/sections within Bookshelf books';
COMMENT ON TABLE book_authors IS 'Authors and editors of Bookshelf content';
COMMENT ON TABLE book_mesh_terms IS 'MeSH terms assigned to books and chapters';
COMMENT ON TABLE book_references IS 'Citations between books/chapters and journal articles';
COMMENT ON TABLE bookshelf_collections IS 'Bookshelf thematic collections';
COMMENT ON FUNCTION pubmed.search_books IS 'Search across books and chapters by keyword';
COMMENT ON FUNCTION pubmed.book_article_crossref IS 'Find journal articles referenced by books';
COMMENT ON FUNCTION pubmed.search_all IS 'Master search across ALL PubMed sources: MEDLINE + PMC + Bookshelf, in any language';
COMMENT ON VIEW v_pubmed_complete_coverage IS 'Coverage across all three PubMed components';
