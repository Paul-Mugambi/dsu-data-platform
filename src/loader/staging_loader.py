"""
Load parsed PubMed data into PostgreSQL staging tables using COPY.
This is the fastest way to bulk-load data into PostgreSQL.
"""
import io
from typing import List, Dict, Any
from src.utils.db import get_connection
from src.utils.logger import get_logger

log = get_logger("staging_loader")


def _escape_copy(val) -> str:
    """Escape a value for PostgreSQL COPY text format."""
    if val is None:
        return "\\N"
    s = str(val)
    s = s.replace("\\", "\\\\")  # must be first
    s = s.replace("\n", "\\n")
    s = s.replace("\r", "\\r")
    s = s.replace("\t", "\\t")
    return s


def _to_copy_buffer(rows: List[Dict], columns: List[str]) -> io.StringIO:
    """Convert list of dicts to a tab-delimited StringIO buffer for COPY."""
    buffer = io.StringIO()
    for row in rows:
        line = "\t".join(_escape_copy(row.get(col)) for col in columns)
        buffer.write(line + "\n")
    buffer.seek(0)
    return buffer


class StagingLoader:
    """Load parsed data into staging tables via PostgreSQL COPY."""

    # Column definitions for each staging table
    COLUMNS = {
        "stg_publications": [
            "pmid", "title", "abstract", "doi", "pmc_id",
            "journal_title", "journal_iso", "journal_issn",
            "volume", "issue", "pages", "pub_date", "pub_year",
            "pub_month", "pub_day", "language", "country",
            "medline_status", "date_created", "date_completed",
            "date_revised", "batch_id",
        ],
        "stg_authors": [
            "pmid", "last_name", "fore_name", "initials", "orcid",
            "author_order", "is_collective", "collective_name",
            "affiliations", "batch_id",
        ],
        "stg_mesh_terms": [
            "pmid", "descriptor_ui", "descriptor_name",
            "qualifier_ui", "qualifier_name", "is_major_topic", "batch_id",
        ],
        "stg_keywords": [
            "pmid", "keyword", "is_major_topic", "batch_id",
        ],
        "stg_publication_types": [
            "pmid", "type_ui", "type_name", "batch_id",
        ],
        "stg_grants": [
            "pmid", "grant_id", "acronym", "agency", "country", "batch_id",
        ],
        "stg_references": [
            "pmid", "cited_pmid", "batch_id",
        ],
    }

    def truncate_staging(self):
        """Clear all staging tables before a fresh load."""
        log.info("Truncating staging tables...")
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT pubmed.truncate_staging()")
        log.info("Staging tables truncated")

    def load_batch(self, articles: List[Dict[str, Any]], batch_id: int) -> Dict[str, int]:
        """
        Load a batch of parsed articles into staging tables.

        Args:
            articles: List of parsed article dicts from xml_parser
            batch_id: Batch ID for tracking

        Returns:
            Dict of table → row counts loaded
        """
        # Accumulate rows per table
        rows = {table: [] for table in self.COLUMNS}

        for art in articles:
            pub = art["publication"]
            pub["batch_id"] = batch_id
            if pub.get("doi") and len(str(pub["doi"])) > 255:
                pub["doi"] = str(pub["doi"])[:255]
            rows["stg_publications"].append(pub)

            for author in art["authors"]:
                author["batch_id"] = batch_id
                rows["stg_authors"].append(author)

            for mesh in art["mesh_terms"]:
                mesh["batch_id"] = batch_id
                rows["stg_mesh_terms"].append(mesh)

            for kw in art["keywords"]:
                kw["batch_id"] = batch_id
                rows["stg_keywords"].append(kw)

            for pt in art["publication_types"]:
                pt["batch_id"] = batch_id
                rows["stg_publication_types"].append(pt)

            for grant in art["grants"]:
                grant["batch_id"] = batch_id
                if grant.get("grant_id") and len(str(grant["grant_id"])) > 255:
                    grant["grant_id"] = str(grant["grant_id"])[:255]
                rows["stg_grants"].append(grant)

            for ref in art["references"]:
                ref["batch_id"] = batch_id
                rows["stg_references"].append(ref)

        # COPY each table
        counts = {}
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                for table, columns in self.COLUMNS.items():
                    if not rows[table]:
                        counts[table] = 0
                        continue

                    buffer = _to_copy_buffer(rows[table], columns)
                    cur.copy_from(
                        buffer,
                        table,
                        sep="\t",
                        null="\\N",
                        columns=columns,
                    )
                    counts[table] = len(rows[table])
                    log.debug(f"  {table}: {counts[table]:,} rows")

        total_pubs = counts.get("stg_publications", 0)
        log.info(
            f"Staged batch #{batch_id}: {total_pubs} publications, "
            f"{counts.get('stg_authors', 0)} authors, "
            f"{counts.get('stg_mesh_terms', 0)} MeSH terms"
        )
        return counts
