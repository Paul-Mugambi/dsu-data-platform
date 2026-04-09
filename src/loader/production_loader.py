"""
Load data from staging tables into production tables.
Uses INSERT ... ON CONFLICT (upsert) for idempotent loads.
"""
from src.utils.db import get_connection
from src.utils.logger import get_logger

log = get_logger("production_loader")


class ProductionLoader:
    """Upsert data from staging → production tables."""

    def load_from_staging(self, batch_id: int = None) -> dict:
        """
        Move data from staging to production tables.

        Args:
            batch_id: If provided, only load records for this batch.
                     If None, load all records in staging.

        Returns:
            Dict of table → rows upserted.
        """
        where_clause = f"WHERE batch_id = {batch_id}" if batch_id else ""
        counts = {}

        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")

                # ── Publications ────────────────────────────────────
                cur.execute(f"""
                    INSERT INTO publications (
                        pmid, title, abstract, doi, pmc_id,
                        journal_title, journal_iso, journal_issn,
                        volume, issue, pages, pub_date, pub_year,
                        pub_month, pub_day, language, country,
                        medline_status, date_created, date_completed,
                        date_revised
                    )
                    SELECT
                        pmid, title, abstract, doi, pmc_id,
                        journal_title, journal_iso, journal_issn,
                        volume, issue, pages, pub_date::date, pub_year,
                        pub_month, pub_day, language, country,
                        medline_status, date_created::date, date_completed::date,
                        date_revised::date
                    FROM stg_publications
                    {where_clause}
                    ON CONFLICT (pmid, pub_year) DO UPDATE SET
                        title = EXCLUDED.title,
                        abstract = EXCLUDED.abstract,
                        doi = EXCLUDED.doi,
                        pmc_id = EXCLUDED.pmc_id,
                        journal_title = EXCLUDED.journal_title,
                        journal_iso = EXCLUDED.journal_iso,
                        journal_issn = EXCLUDED.journal_issn,
                        volume = EXCLUDED.volume,
                        issue = EXCLUDED.issue,
                        pages = EXCLUDED.pages,
                        pub_date = EXCLUDED.pub_date,
                        language = EXCLUDED.language,
                        country = EXCLUDED.country,
                        medline_status = EXCLUDED.medline_status,
                        date_completed = EXCLUDED.date_completed,
                        date_revised = EXCLUDED.date_revised,
                        updated_at = NOW()
                """)
                counts["publications"] = cur.rowcount
                log.info(f"  publications: {cur.rowcount:,} rows upserted")

                # ── Authors (delete + re-insert per PMID) ──────────
                # Delete existing authors for PMIDs in this batch
                cur.execute(f"""
                    DELETE FROM authors
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_authors {where_clause})
                """)

                cur.execute(f"""
                    INSERT INTO authors (
                        pmid, last_name, fore_name, initials, orcid,
                        author_order, is_collective, collective_name
                    )
                    SELECT
                        pmid, last_name, fore_name, initials, orcid,
                        author_order, is_collective, collective_name
                    FROM stg_authors
                    {where_clause}
                """)
                counts["authors"] = cur.rowcount
                log.info(f"  authors: {cur.rowcount:,} rows inserted")

                # Insert affiliations from staging
                cur.execute(f"""
                    INSERT INTO author_affiliations (author_id, affiliation)
                    SELECT a.id, unnest(string_to_array(sa.affiliations, '; '))
                    FROM stg_authors sa
                    JOIN authors a ON a.pmid = sa.pmid AND a.author_order = sa.author_order
                    WHERE sa.affiliations IS NOT NULL
                    {"AND sa.batch_id = " + str(batch_id) if batch_id else ""}
                """)
                counts["affiliations"] = cur.rowcount

                # ── MeSH Terms ─────────────────────────────────────
                cur.execute(f"""
                    DELETE FROM mesh_terms
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_mesh_terms {where_clause})
                """)
                cur.execute(f"""
                    INSERT INTO mesh_terms (
                        pmid, descriptor_ui, descriptor_name,
                        qualifier_ui, qualifier_name, is_major_topic
                    )
                    SELECT
                        pmid, descriptor_ui, descriptor_name,
                        qualifier_ui, qualifier_name, is_major_topic
                    FROM stg_mesh_terms
                    {where_clause}
                """)
                counts["mesh_terms"] = cur.rowcount
                log.info(f"  mesh_terms: {cur.rowcount:,} rows inserted")

                # ── Keywords ───────────────────────────────────────
                cur.execute(f"""
                    DELETE FROM keywords
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_keywords {where_clause})
                """)
                cur.execute(f"""
                    INSERT INTO keywords (pmid, keyword, is_major_topic)
                    SELECT pmid, keyword, is_major_topic
                    FROM stg_keywords
                    {where_clause}
                """)
                counts["keywords"] = cur.rowcount

                # ── Publication Types ──────────────────────────────
                cur.execute(f"""
                    DELETE FROM publication_types
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_publication_types {where_clause})
                """)
                cur.execute(f"""
                    INSERT INTO publication_types (pmid, type_ui, type_name)
                    SELECT pmid, type_ui, type_name
                    FROM stg_publication_types
                    {where_clause}
                """)
                counts["publication_types"] = cur.rowcount

                # ── Grants ─────────────────────────────────────────
                cur.execute(f"""
                    DELETE FROM grants
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_grants {where_clause})
                """)
                cur.execute(f"""
                    INSERT INTO grants (pmid, grant_id, acronym, agency, country)
                    SELECT pmid, grant_id, acronym, agency, country
                    FROM stg_grants
                    {where_clause}
                """)
                counts["grants"] = cur.rowcount

                # ── References ─────────────────────────────────────
                cur.execute(f"""
                    DELETE FROM article_references
                    WHERE pmid IN (SELECT DISTINCT pmid FROM stg_references {where_clause})
                """)
                cur.execute(f"""
                    INSERT INTO article_references (pmid, cited_pmid)
                    SELECT pmid, cited_pmid
                    FROM stg_references
                    {where_clause}
                """)
                counts["references"] = cur.rowcount

        total = sum(counts.values())
        log.info(f"Production load complete: {total:,} total rows across all tables")
        return counts
