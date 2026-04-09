-- ============================================
-- 01: Create Database
-- Run as superuser / admin
-- ============================================

CREATE DATABASE pubmed_db
    WITH
    OWNER = current_user
    ENCODING = 'UTF8'
    LC_COLLATE = 'en_US.UTF-8'
    LC_CTYPE = 'en_US.UTF-8'
    TEMPLATE = template0;

-- Connect to pubmed_db before running remaining scripts
\c pubmed_db;

-- Create schema
CREATE SCHEMA IF NOT EXISTS pubmed;

-- Set default search path
ALTER DATABASE pubmed_db SET search_path TO pubmed, public;

COMMENT ON SCHEMA pubmed IS 'PubMed bibliographic data — Technopolis DSU';
