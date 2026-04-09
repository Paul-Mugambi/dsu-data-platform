-- ============================================
-- 03: Create Indexes
-- Run AFTER initial data load for best performance
-- ============================================

SET search_path TO pubmed, public;

-- Publications
CREATE INDEX IF NOT EXISTS idx_pub_doi ON publications (doi) WHERE doi IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_pub_pmc ON publications (pmc_id) WHERE pmc_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_pub_journal ON publications (journal_iso);
CREATE INDEX IF NOT EXISTS idx_pub_date ON publications (pub_date);
CREATE INDEX IF NOT EXISTS idx_pub_year ON publications (pub_year);
CREATE INDEX IF NOT EXISTS idx_pub_language ON publications (language);
CREATE INDEX IF NOT EXISTS idx_pub_fulltext ON publications USING GIN (abstract_tsvector);

-- Authors
CREATE INDEX IF NOT EXISTS idx_auth_pmid ON authors (pmid);
CREATE INDEX IF NOT EXISTS idx_auth_name ON authors (last_name, fore_name);
CREATE INDEX IF NOT EXISTS idx_auth_orcid ON authors (orcid) WHERE orcid IS NOT NULL;

-- Author Affiliations
CREATE INDEX IF NOT EXISTS idx_affil_author ON author_affiliations (author_id);

-- MeSH Terms
CREATE INDEX IF NOT EXISTS idx_mesh_pmid ON mesh_terms (pmid);
CREATE INDEX IF NOT EXISTS idx_mesh_descriptor ON mesh_terms (descriptor_ui);
CREATE INDEX IF NOT EXISTS idx_mesh_name ON mesh_terms (descriptor_name);
CREATE INDEX IF NOT EXISTS idx_mesh_major ON mesh_terms (pmid) WHERE is_major_topic = TRUE;

-- Keywords
CREATE INDEX IF NOT EXISTS idx_kw_pmid ON keywords (pmid);
CREATE INDEX IF NOT EXISTS idx_kw_text ON keywords USING GIN (to_tsvector('english', keyword));

-- Publication Types
CREATE INDEX IF NOT EXISTS idx_pt_pmid ON publication_types (pmid);
CREATE INDEX IF NOT EXISTS idx_pt_name ON publication_types (type_name);

-- Grants
CREATE INDEX IF NOT EXISTS idx_grant_pmid ON grants (pmid);
CREATE INDEX IF NOT EXISTS idx_grant_agency ON grants (agency);

-- References
CREATE INDEX IF NOT EXISTS idx_ref_pmid ON article_references (pmid);
CREATE INDEX IF NOT EXISTS idx_ref_cited ON article_references (cited_pmid);

-- Job Tracking
CREATE INDEX IF NOT EXISTS idx_job_status ON harvest_jobs (status);
CREATE INDEX IF NOT EXISTS idx_batch_status ON load_batches (status);
CREATE INDEX IF NOT EXISTS idx_batch_job ON load_batches (job_id);
