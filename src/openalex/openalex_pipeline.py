"""
OpenAlex API Client & Pipeline

Fetches OpenAlex data for PubMed publications via DOI matching.
OpenAlex API: https://docs.openalex.org/

No API key required. Polite pool (faster) requires mailto parameter.
Rate limit: 100,000 requests/day (no key), unlimited with polite pool.

Usage:
    python -m src.openalex.openalex_pipeline --limit 1000
    python -m src.openalex.openalex_pipeline --doi "10.1080/21645515.2019.1669415"
    python -m src.openalex.openalex_pipeline --mesh "Malaria Vaccines"
"""
import argparse
import time
import requests
from typing import Optional, Dict, List, Any
from config.settings import NCBI_EMAIL
from src.utils.db import get_connection, get_cursor
from src.utils.logger import get_logger

log = get_logger("openalex")

OPENALEX_API = "https://api.openalex.org"


class OpenAlexClient:
    """Client for the OpenAlex REST API."""

    def __init__(self, email: str = None):
        self.session = requests.Session()
        self.email = email or NCBI_EMAIL
        # Polite pool: add mailto for faster rate limits
        self.session.params = {}
        if self.email:
            self.session.params["mailto"] = self.email
            log.info(f"Using polite pool (mailto: {self.email})")
        self._last_request_time = 0
        self._delay = 0.1  # 10 req/sec for polite pool

    def _rate_limit(self):
        elapsed = time.time() - self._last_request_time
        if elapsed < self._delay:
            time.sleep(self._delay - elapsed)
        self._last_request_time = time.time()

    def _request(self, url: str, params: dict = None, retries: int = 3) -> Optional[dict]:
        for attempt in range(1, retries + 1):
            self._rate_limit()
            try:
                resp = self.session.get(url, params=params or {}, timeout=30)
                if resp.status_code == 404:
                    return None
                if resp.status_code == 429:
                    wait = 2 ** attempt
                    log.warning(f"Rate limited, waiting {wait}s...")
                    time.sleep(wait)
                    continue
                resp.raise_for_status()
                return resp.json()
            except requests.RequestException as e:
                log.warning(f"Request failed (attempt {attempt}/{retries}): {e}")
                if attempt < retries:
                    time.sleep(2 ** attempt)
                else:
                    return None
        return None

    # ── Single work by DOI ──────────────────────────────────────────

    def get_work_by_doi(self, doi: str) -> Optional[dict]:
        """Fetch a single work by DOI."""
        clean_doi = doi.lower().strip()
        url = f"{OPENALEX_API}/works/doi:{clean_doi}"
        data = self._request(url)
        if data and data.get("id"):
            log.debug(f"Found: {doi} → {data['id']}")
            return data
        return None

    # ── Batch works by DOIs (filter endpoint) ───────────────────────

    def get_works_by_dois(self, dois: List[str], per_page: int = 50) -> List[dict]:
        """Fetch multiple works by DOI using the filter endpoint. Max ~50 DOIs per call."""
        results = []
        # OpenAlex filter accepts pipe-separated DOIs
        for i in range(0, len(dois), per_page):
            batch = dois[i:i + per_page]
            doi_filter = "|".join([f"https://doi.org/{d.lower().strip()}" for d in batch])
            params = {
                "filter": f"doi:{doi_filter}",
                "per_page": per_page,
                "select": "id,doi,title,cited_by_count,publication_year,publication_date,"
                          "primary_location,open_access,type,language,authorships,"
                          "primary_topic,topics,referenced_works,is_retracted,is_paratext,"
                          "cited_by_api_url,counts_by_year",
            }
            data = self._request(f"{OPENALEX_API}/works", params)
            if data and "results" in data:
                results.extend(data["results"])
                log.info(f"Batch {i // per_page + 1}: {len(data['results'])} works found")
        return results

    # ── Search works by query ───────────────────────────────────────

    def search_works(self, query: str, per_page: int = 50, max_results: int = 200) -> List[dict]:
        """Search OpenAlex works by text query."""
        results = []
        cursor = "*"
        while len(results) < max_results and cursor:
            params = {
                "search": query,
                "per_page": min(per_page, max_results - len(results)),
                "cursor": cursor,
            }
            data = self._request(f"{OPENALEX_API}/works", params)
            if not data or "results" not in data:
                break
            results.extend(data["results"])
            cursor = data.get("meta", {}).get("next_cursor")
            if not data["results"]:
                break
        return results[:max_results]


def parse_openalex_work(work: dict) -> Dict[str, Any]:
    """Parse an OpenAlex work JSON into structured data for our tables."""
    oa_id = work.get("id", "").replace("https://openalex.org/", "")
    doi_raw = work.get("doi") or ""
    doi = doi_raw.replace("https://doi.org/", "").lower().strip() if doi_raw else None

    # Primary location (journal/source)
    primary_loc = work.get("primary_location") or {}
    source = primary_loc.get("source") or {}

    # Open access
    oa_info = work.get("open_access") or {}

    # Primary topic
    primary_topic = work.get("primary_topic") or {}

    parsed_work = {
        "openalex_id": oa_id,
        "pmid": None,  # Will be matched later
        "doi": doi,
        "title": work.get("title"),
        "cited_by_count": work.get("cited_by_count", 0),
        "cited_by_api_url": work.get("cited_by_api_url"),
        "publication_year": work.get("publication_year"),
        "publication_date": work.get("publication_date"),
        "source_name": source.get("display_name"),
        "source_issn": (source.get("issn_l") or [None])[0] if isinstance(source.get("issn_l"), list) else source.get("issn_l"),
        "source_type": source.get("type"),
        "source_is_oa": source.get("is_oa"),
        "is_oa": oa_info.get("is_oa", False),
        "oa_status": oa_info.get("oa_status", "closed"),
        "oa_url": oa_info.get("oa_url"),
        "work_type": work.get("type"),
        "language": work.get("language"),
        "primary_topic": primary_topic.get("display_name"),
        "primary_subfield": (primary_topic.get("subfield") or {}).get("display_name"),
        "primary_field": (primary_topic.get("field") or {}).get("display_name"),
        "primary_domain": (primary_topic.get("domain") or {}).get("display_name"),
        "authors_count": len(work.get("authorships", [])),
        "references_count": len(work.get("referenced_works", [])),
        "related_works_count": len(work.get("related_works", [])),
        "is_retracted": work.get("is_retracted", False),
        "is_paratext": work.get("is_paratext", False),
    }

    # Parse authors
    authors = []
    for authorship in work.get("authorships", []):
        author_info = authorship.get("author") or {}
        institutions = authorship.get("institutions") or []
        inst = institutions[0] if institutions else {}

        orcid_raw = author_info.get("orcid") or ""
        orcid = orcid_raw.replace("https://orcid.org/", "") if orcid_raw else None

        authors.append({
            "openalex_work_id": oa_id,
            "openalex_author_id": (author_info.get("id") or "").replace("https://openalex.org/", ""),
            "author_name": author_info.get("display_name"),
            "author_position": authorship.get("author_position"),
            "orcid": orcid,
            "institution_name": inst.get("display_name"),
            "institution_ror": (inst.get("ror") or "").replace("https://ror.org/", "") if inst.get("ror") else None,
            "institution_country": inst.get("country_code"),
            "institution_type": inst.get("type"),
            "raw_affiliation": authorship.get("raw_affiliation_string"),
        })

    # Parse topics
    topics = []
    for topic in work.get("topics", []):
        topics.append({
            "openalex_work_id": oa_id,
            "topic_name": topic.get("display_name"),
            "topic_score": topic.get("score"),
            "subfield": (topic.get("subfield") or {}).get("display_name"),
            "field": (topic.get("field") or {}).get("display_name"),
            "domain": (topic.get("domain") or {}).get("display_name"),
        })

    # Parse references
    references = []
    for ref_url in work.get("referenced_works", []):
        ref_id = ref_url.replace("https://openalex.org/", "")
        references.append({
            "openalex_work_id": oa_id,
            "cited_openalex_id": ref_id,
        })

    return {
        "work": parsed_work,
        "authors": authors,
        "topics": topics,
        "references": references,
    }


class OpenAlexPipeline:
    """Fetch OpenAlex data for PubMed publications and store in PostgreSQL."""

    def __init__(self, email: str = None):
        self.client = OpenAlexClient(email)
        self.stats = {"attempted": 0, "found": 0, "stored": 0, "not_found": 0, "failed": 0}

    def get_pending_dois(self, limit: int = 1000, mesh_filter: str = None) -> List[dict]:
        """Get PubMed publications with DOIs that haven't been fetched from OpenAlex yet."""
        with get_cursor() as cur:
            cur.execute("SET search_path TO pubmed, public")
            mesh_join = ""
            mesh_where = ""
            if mesh_filter:
                mesh_join = "JOIN mesh_terms m ON m.pmid = p.pmid"
                mesh_where = f"AND m.descriptor_name ILIKE '%{mesh_filter}%' AND m.is_major_topic = TRUE"

            cur.execute(f"""
                SELECT p.pmid, p.doi, p.title
                FROM publications p
                {mesh_join}
                WHERE p.doi IS NOT NULL
                  AND NOT EXISTS (
                      SELECT 1 FROM openalex_works oa
                      WHERE LOWER(oa.doi) = LOWER(p.doi)
                  )
                  AND NOT EXISTS (
                      SELECT 1 FROM openalex_fetch_log fl
                      WHERE LOWER(fl.doi) = LOWER(p.doi)
                        AND fl.status IN ('fetched', 'not_found')
                  )
                  {mesh_where}
                ORDER BY p.pub_year DESC
                LIMIT %s
            """, (limit,))
            rows = cur.fetchall()

        papers = [{"pmid": r[0], "doi": r[1], "title": r[2]} for r in rows]
        log.info(f"Found {len(papers)} publications pending OpenAlex enrichment")
        return papers

    def run(self, papers: List[dict], batch_size: int = 50):
        """Fetch and store OpenAlex data for a list of PubMed papers."""
        total = len(papers)
        log.info(f"OpenAlex enrichment pipeline: {total} papers")

        for i in range(0, total, batch_size):
            batch = papers[i:i + batch_size]
            dois = [p["doi"] for p in batch]
            pmid_map = {p["doi"].lower().strip(): p["pmid"] for p in batch}

            self.stats["attempted"] += len(batch)

            # Batch fetch from OpenAlex
            works = self.client.get_works_by_dois(dois)
            found_dois = set()

            for work in works:
                try:
                    parsed = parse_openalex_work(work)
                    doi = parsed["work"]["doi"]
                    if doi:
                        found_dois.add(doi)
                        parsed["work"]["pmid"] = pmid_map.get(doi)
                        self._store(parsed)
                        self._log_fetch(doi, pmid_map.get(doi), "fetched", parsed["work"]["openalex_id"])
                        self.stats["found"] += 1
                        self.stats["stored"] += 1
                except Exception as e:
                    log.warning(f"Error storing work: {e}")
                    self.stats["failed"] += 1

            # Log not-found DOIs
            for p in batch:
                doi = p["doi"].lower().strip()
                if doi not in found_dois:
                    self._log_fetch(p["doi"], p["pmid"], "not_found")
                    self.stats["not_found"] += 1

            # Progress
            done = min(i + batch_size, total)
            log.info(f"Progress: {done}/{total} | Found: {self.stats['found']} | Not found: {self.stats['not_found']}")

        log.info("=" * 60)
        log.info("OpenAlex Pipeline Complete")
        log.info(f"  Attempted:  {self.stats['attempted']}")
        log.info(f"  Found:      {self.stats['found']}")
        log.info(f"  Stored:     {self.stats['stored']}")
        log.info(f"  Not found:  {self.stats['not_found']}")
        log.info(f"  Failed:     {self.stats['failed']}")

    def _store(self, parsed: Dict):
        """Store parsed OpenAlex data in PostgreSQL."""
        w = parsed["work"]
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")

                # Upsert work
                cur.execute("""
                    INSERT INTO openalex_works (
                        openalex_id, pmid, doi, title, cited_by_count, cited_by_api_url,
                        publication_year, publication_date, source_name, source_issn,
                        source_type, source_is_oa, is_oa, oa_status, oa_url,
                        work_type, language, primary_topic, primary_subfield,
                        primary_field, primary_domain, authors_count, references_count,
                        related_works_count, is_retracted, is_paratext
                    ) VALUES (
                        %s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s
                    )
                    ON CONFLICT (openalex_id) DO UPDATE SET
                        cited_by_count = EXCLUDED.cited_by_count,
                        is_oa = EXCLUDED.is_oa,
                        oa_status = EXCLUDED.oa_status,
                        oa_url = EXCLUDED.oa_url,
                        is_retracted = EXCLUDED.is_retracted,
                        updated_at = NOW()
                """, (
                    w["openalex_id"], w["pmid"], w["doi"], w["title"],
                    w["cited_by_count"], w["cited_by_api_url"],
                    w["publication_year"], w["publication_date"],
                    w["source_name"], w["source_issn"], w["source_type"],
                    w["source_is_oa"], w["is_oa"], w["oa_status"], w["oa_url"],
                    w["work_type"], w["language"], w["primary_topic"],
                    w["primary_subfield"], w["primary_field"], w["primary_domain"],
                    w["authors_count"], w["references_count"],
                    w["related_works_count"], w["is_retracted"], w["is_paratext"],
                ))

                # Delete old authors/topics/refs for this work (refresh)
                cur.execute("DELETE FROM openalex_authors WHERE openalex_work_id = %s", (w["openalex_id"],))
                cur.execute("DELETE FROM openalex_topics WHERE openalex_work_id = %s", (w["openalex_id"],))
                cur.execute("DELETE FROM openalex_references WHERE openalex_work_id = %s", (w["openalex_id"],))

                # Insert authors
                for a in parsed["authors"]:
                    cur.execute("""
                        INSERT INTO openalex_authors (
                            openalex_work_id, openalex_author_id, author_name,
                            author_position, orcid, institution_name, institution_ror,
                            institution_country, institution_type, raw_affiliation
                        ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
                    """, (
                        a["openalex_work_id"], a["openalex_author_id"], a["author_name"],
                        a["author_position"], a["orcid"], a["institution_name"],
                        a["institution_ror"], a["institution_country"],
                        a["institution_type"], a["raw_affiliation"],
                    ))

                # Insert topics (top 5 only)
                for t in parsed["topics"][:5]:
                    cur.execute("""
                        INSERT INTO openalex_topics (
                            openalex_work_id, topic_name, topic_score,
                            subfield, field, domain
                        ) VALUES (%s,%s,%s,%s,%s,%s)
                    """, (
                        t["openalex_work_id"], t["topic_name"], t["topic_score"],
                        t["subfield"], t["field"], t["domain"],
                    ))

                # Insert references (limit to 100 per work for space)
                for r in parsed["references"][:100]:
                    cur.execute("""
                        INSERT INTO openalex_references (openalex_work_id, cited_openalex_id)
                        VALUES (%s, %s)
                    """, (r["openalex_work_id"], r["cited_openalex_id"]))

    def _log_fetch(self, doi: str, pmid: int = None, status: str = "fetched",
                    openalex_id: str = None, error: str = None):
        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")
                cur.execute("""
                    INSERT INTO openalex_fetch_log (doi, pmid, status, openalex_id, error_message)
                    VALUES (%s, %s, %s, %s, %s)
                """, (doi, pmid, status, openalex_id, error))


def main():
    parser = argparse.ArgumentParser(description="OpenAlex Enrichment Pipeline")
    parser.add_argument("--limit", type=int, default=1000, help="Max papers to enrich (default: 1000)")
    parser.add_argument("--doi", type=str, help="Fetch a single DOI")
    parser.add_argument("--mesh", type=str, help="Filter by MeSH term")
    parser.add_argument("--email", type=str, help="Email for polite pool (faster API)")
    parser.add_argument("--batch-size", type=int, default=50, help="DOIs per API call (max 50)")

    args = parser.parse_args()
    pipeline = OpenAlexPipeline(email=args.email)

    if args.doi:
        work = pipeline.client.get_work_by_doi(args.doi)
        if work:
            parsed = parse_openalex_work(work)
            pipeline._store(parsed)
            log.info(f"Stored: {parsed['work']['openalex_id']} | Citations: {parsed['work']['cited_by_count']}")
        else:
            log.info(f"DOI not found in OpenAlex: {args.doi}")
    else:
        papers = pipeline.get_pending_dois(limit=args.limit, mesh_filter=args.mesh)
        if papers:
            pipeline.run(papers, batch_size=args.batch_size)
        else:
            log.info("No papers pending enrichment. All DOIs already fetched or no DOIs in database.")


if __name__ == "__main__":
    main()
