"""
PMC Full-Text Pipeline

Orchestrates the full flow:
  1. Find papers in your DB that have pmc_id but no full text yet
  2. Fetch full text from PMC API
  3. Parse XML into structured sections
  4. Store in full_texts table

Usage:
    python -m src.pmc.pmc_pipeline --limit 100
    python -m src.pmc.pmc_pipeline --pmc-ids PMC9999999 PMC8888888
    python -m src.pmc.pmc_pipeline --query "malaria vaccine"
"""
import argparse
import sys
from typing import List, Optional
from src.pmc.pmc_client import PMCClient
from src.pmc.pmc_parser import parse_pmc_article
from src.utils.db import get_connection, get_cursor
from src.utils.logger import get_logger

log = get_logger("pmc_pipeline")


class PMCPipeline:
    """End-to-end pipeline for downloading and storing PMC full texts."""

    def __init__(self):
        self.client = PMCClient()
        self.stats = {
            "attempted": 0,
            "downloaded": 0,
            "parsed": 0,
            "stored": 0,
            "failed": 0,
            "not_available": 0,
        }

    # ── Find papers needing full text ───────────────────────────────

    def get_pending_pmc_ids(self, limit: int = 100) -> List[dict]:
        """
        Find papers in publications that have pmc_id
        but haven't been downloaded yet.
        """
        with get_cursor() as cur:
            cur.execute("SET search_path TO pubmed, public")
            cur.execute("""
                SELECT p.pmid, p.pmc_id, p.title
                FROM publications p
                LEFT JOIN full_texts ft ON ft.pmid = p.pmid
                LEFT JOIN pmc_download_log dl ON dl.pmid = p.pmid
                    AND dl.status IN ('downloaded', 'parsed', 'not_available')
                WHERE p.pmc_id IS NOT NULL
                  AND ft.pmid IS NULL
                  AND dl.pmid IS NULL
                ORDER BY p.pub_year DESC
                LIMIT %s
            """, (limit,))
            rows = cur.fetchall()

        papers = [{"pmid": r[0], "pmc_id": r[1], "title": r[2]} for r in rows]
        log.info(f"Found {len(papers)} papers pending full-text download")
        return papers

    def get_pmc_ids_for_query(self, query: str, limit: int = 100) -> List[dict]:
        """Find papers matching a search query that have PMC full text available."""
        with get_cursor() as cur:
            cur.execute("SET search_path TO pubmed, public")
            cur.execute("""
                SELECT p.pmid, p.pmc_id, p.title
                FROM publications p
                LEFT JOIN full_texts ft ON ft.pmid = p.pmid
                WHERE p.pmc_id IS NOT NULL
                  AND ft.pmid IS NULL
                  AND p.abstract_tsvector @@ websearch_to_tsquery('english', %s)
                ORDER BY p.pub_year DESC
                LIMIT %s
            """, (query, limit))
            rows = cur.fetchall()

        papers = [{"pmid": r[0], "pmc_id": r[1], "title": r[2]} for r in rows]
        log.info(f"Found {len(papers)} papers matching '{query}' pending download")
        return papers

    # ── Process single article ──────────────────────────────────────

    def process_article(self, pmid: int, pmc_id: str) -> bool:
        """
        Fetch, parse, and store a single PMC article.

        Returns:
            True if successfully stored, False otherwise.
        """
        self.stats["attempted"] += 1

        # Fetch XML
        xml_text = self.client.fetch_fulltext_xml(pmc_id)
        if not xml_text:
            self._log_download(pmid, pmc_id, "not_available", "No content returned")
            self.stats["not_available"] += 1
            return False

        self.stats["downloaded"] += 1
        self._log_download(pmid, pmc_id, "downloaded", file_size=len(xml_text))

        # Parse
        parsed = parse_pmc_article(xml_text)
        if not parsed or not parsed.get("full_text"):
            self._log_download(pmid, pmc_id, "failed", "Parse returned no text")
            self.stats["failed"] += 1
            return False

        self.stats["parsed"] += 1

        # Use the PMID from our database (more reliable than XML)
        parsed["pmid"] = pmid

        # Store
        try:
            self._store_fulltext(parsed, xml_text)
            self._update_download_status(pmid, pmc_id, "parsed")
            self.stats["stored"] += 1
            return True
        except Exception as e:
            self._log_download(pmid, pmc_id, "failed", str(e))
            self.stats["failed"] += 1
            log.error(f"Failed to store {pmc_id}: {e}")
            return False

    # ── Batch process ───────────────────────────────────────────────

    def run(self, papers: List[dict]):
        """
        Process a list of papers.

        Args:
            papers: List of dicts with pmid, pmc_id, title
        """
        total = len(papers)
        log.info(f"Starting PMC download pipeline: {total} articles")
        log.info("=" * 60)

        for i, paper in enumerate(papers, 1):
            pmid = paper["pmid"]
            pmc_id = paper["pmc_id"]
            title = (paper.get("title") or "")[:80]

            log.info(f"[{i}/{total}] {pmc_id} | {title}...")
            self.process_article(pmid, pmc_id)

            # Progress update every 10 articles
            if i % 10 == 0:
                log.info(
                    f"Progress: {i}/{total} | "
                    f"Stored: {self.stats['stored']} | "
                    f"Failed: {self.stats['failed']} | "
                    f"N/A: {self.stats['not_available']}"
                )

        log.info("=" * 60)
        log.info("PMC Pipeline Complete")
        log.info(f"  Attempted:     {self.stats['attempted']}")
        log.info(f"  Downloaded:    {self.stats['downloaded']}")
        log.info(f"  Parsed:        {self.stats['parsed']}")
        log.info(f"  Stored:        {self.stats['stored']}")
        log.info(f"  Not available: {self.stats['not_available']}")
        log.info(f"  Failed:        {self.stats['failed']}")

    # ── Database helpers ────────────────────────────────────────────

    def _store_fulltext(self, parsed: dict, raw_xml: str):
        """Insert parsed full text into the full_texts table."""
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                cur.execute("""
                    INSERT INTO full_texts (
                        pmid, pmc_id, full_text,
                        section_intro, section_methods,
                        section_results, section_discussion,
                        section_conclusion,
                        figures_count, tables_count,
                        references_count, supplementary_count,
                        source, xml_raw
                    ) VALUES (
                        %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s
                    )
                    ON CONFLICT (pmid) DO UPDATE SET
                        full_text = EXCLUDED.full_text,
                        section_intro = EXCLUDED.section_intro,
                        section_methods = EXCLUDED.section_methods,
                        section_results = EXCLUDED.section_results,
                        section_discussion = EXCLUDED.section_discussion,
                        section_conclusion = EXCLUDED.section_conclusion,
                        figures_count = EXCLUDED.figures_count,
                        tables_count = EXCLUDED.tables_count,
                        references_count = EXCLUDED.references_count,
                        supplementary_count = EXCLUDED.supplementary_count,
                        xml_raw = EXCLUDED.xml_raw,
                        parsed_at = NOW()
                """, (
                    parsed["pmid"],
                    parsed["pmc_id"],
                    parsed["full_text"],
                    parsed.get("section_intro"),
                    parsed.get("section_methods"),
                    parsed.get("section_results"),
                    parsed.get("section_discussion"),
                    parsed.get("section_conclusion"),
                    parsed.get("figures_count", 0),
                    parsed.get("tables_count", 0),
                    parsed.get("references_count", 0),
                    parsed.get("supplementary_count", 0),
                    "pmc_api",
                    raw_xml,
                ))

    def _log_download(self, pmid: int, pmc_id: str, status: str,
                       error: str = None, file_size: int = None):
        """Log download attempt."""
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                cur.execute("""
                    INSERT INTO pmc_download_log (pmid, pmc_id, status, error_message, file_size_bytes)
                    VALUES (%s, %s, %s, %s, %s)
                """, (pmid, pmc_id, status, error, file_size))

    def _update_download_status(self, pmid: int, pmc_id: str, status: str):
        """Update the latest download log entry."""
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                cur.execute("""
                    UPDATE pmc_download_log
                    SET status = %s
                    WHERE pmid = %s AND pmc_id = %s
                    AND id = (
                        SELECT MAX(id) FROM pmc_download_log
                        WHERE pmid = %s AND pmc_id = %s
                    )
                """, (status, pmid, pmc_id, pmid, pmc_id))


def main():
    parser = argparse.ArgumentParser(description="PMC Full-Text Download Pipeline")
    parser.add_argument(
        "--limit", type=int, default=100,
        help="Maximum number of articles to download (default: 100)"
    )
    parser.add_argument(
        "--pmc-ids", nargs="+", type=str,
        help="Specific PMC IDs to download (e.g., PMC9999999 PMC8888888)"
    )
    parser.add_argument(
        "--query", type=str,
        help="Download full text for papers matching this search query"
    )

    args = parser.parse_args()
    pipeline = PMCPipeline()

    if args.pmc_ids:
        # Specific PMC IDs
        papers = []
        for pmc_id in args.pmc_ids:
            with get_cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                cur.execute(
                    "SELECT pmid, pmc_id, title FROM publications WHERE pmc_id = %s",
                    (pmc_id,)
                )
                row = cur.fetchone()
                if row:
                    papers.append({"pmid": row[0], "pmc_id": row[1], "title": row[2]})
                else:
                    log.warning(f"{pmc_id} not found in publications table")
    elif args.query:
        papers = pipeline.get_pmc_ids_for_query(args.query, limit=args.limit)
    else:
        papers = pipeline.get_pending_pmc_ids(limit=args.limit)

    if not papers:
        log.info("No articles to download. Either all are downloaded or none have PMC IDs.")
        return

    pipeline.run(papers)


if __name__ == "__main__":
    main()
