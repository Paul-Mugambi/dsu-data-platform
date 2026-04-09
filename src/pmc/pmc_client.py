"""
PubMed Central (PMC) full-text fetcher.

Two data sources:
1. PMC E-utilities API — fetch individual articles by PMC ID
2. PMC Open Access FTP — bulk download of OA articles

The flow:
  Step 1: Query your publications table for records with pmc_id
  Step 2: Check which ones you haven't downloaded yet
  Step 3: Fetch full text via API or OA bulk download
  Step 4: Parse XML into sections (intro, methods, results, discussion)
  Step 5: Store in full_texts table
"""
import time
import requests
from pathlib import Path
from typing import Optional, Dict, List
from lxml import etree
from config.settings import (
    NCBI_API_KEY, NCBI_EMAIL, NCBI_TOOL_NAME,
    EUTILS_BASE, FETCH_DELAY,
)
from src.utils.logger import get_logger

log = get_logger("pmc_client")

EFETCH_PMC_URL = f"{EUTILS_BASE}/efetch.fcgi"
OA_SERVICE_URL = "https://www.ncbi.nlm.nih.gov/pmc/utils/oa/oa.fcgi"


class PMCClient:
    """Client for fetching full-text articles from PubMed Central."""

    def __init__(self):
        self.session = requests.Session()
        self.base_params = {
            "tool": NCBI_TOOL_NAME,
            "email": NCBI_EMAIL,
        }
        if NCBI_API_KEY:
            self.base_params["api_key"] = NCBI_API_KEY

        self._last_request_time = 0

    def _rate_limit(self):
        """Enforce rate limiting."""
        elapsed = time.time() - self._last_request_time
        if elapsed < FETCH_DELAY:
            time.sleep(FETCH_DELAY - elapsed)
        self._last_request_time = time.time()

    def _request(self, url: str, params: dict, retries: int = 3) -> requests.Response:
        """Rate-limited request with retries."""
        merged = {**self.base_params, **params}

        for attempt in range(1, retries + 1):
            self._rate_limit()
            try:
                resp = self.session.get(url, params=merged, timeout=120)
                resp.raise_for_status()
                return resp
            except requests.RequestException as e:
                log.warning(f"Request failed (attempt {attempt}/{retries}): {e}")
                if attempt < retries:
                    time.sleep(2 ** attempt)
                else:
                    raise

    # ── Fetch single article ────────────────────────────────────────

    def fetch_fulltext_xml(self, pmc_id: str) -> Optional[str]:
        """
        Fetch full-text XML for a single PMC article.

        Args:
            pmc_id: PMC identifier (e.g., "PMC9999999" or "9999999")

        Returns:
            Raw XML string or None if not available.
        """
        # Normalize PMC ID
        clean_id = pmc_id.replace("PMC", "").strip()

        params = {
            "db": "pmc",
            "id": clean_id,
            "retmode": "xml",
            "rettype": "full",
        }

        try:
            resp = self._request(EFETCH_PMC_URL, params)
            if resp.text and "<article" in resp.text:
                log.info(f"Fetched PMC{clean_id} ({len(resp.text):,} bytes)")
                return resp.text
            else:
                log.warning(f"PMC{clean_id}: no article content returned")
                return None
        except Exception as e:
            log.error(f"Failed to fetch PMC{clean_id}: {e}")
            return None

    # ── Fetch batch ─────────────────────────────────────────────────

    def fetch_batch(self, pmc_ids: List[str]) -> Dict[str, Optional[str]]:
        """
        Fetch multiple articles. PMC API supports up to 200 IDs per request.

        Returns:
            Dict of pmc_id → xml_string (or None if failed).
        """
        results = {}
        # PMC API allows up to 200 IDs per batch
        batch_size = 200

        for i in range(0, len(pmc_ids), batch_size):
            batch = pmc_ids[i:i + batch_size]
            clean_ids = [pid.replace("PMC", "").strip() for pid in batch]
            id_string = ",".join(clean_ids)

            params = {
                "db": "pmc",
                "id": id_string,
                "retmode": "xml",
                "rettype": "full",
            }

            try:
                resp = self._request(EFETCH_PMC_URL, params)
                # Parse the combined XML and split by article
                parsed = self._split_articles(resp.text)
                results.update(parsed)
                log.info(f"Batch fetched {len(parsed)} articles (batch {i // batch_size + 1})")
            except Exception as e:
                log.error(f"Batch fetch failed: {e}")
                for pid in batch:
                    results[pid] = None

        return results

    def _split_articles(self, xml_text: str) -> Dict[str, str]:
        """Split a multi-article XML response into individual articles."""
        articles = {}
        try:
            # Wrap in root if needed
            if not xml_text.strip().startswith("<?xml"):
                xml_text = '<?xml version="1.0"?>\n<root>' + xml_text + "</root>"

            root = etree.fromstring(xml_text.encode("utf-8"))
            for article in root.findall(".//article"):
                # Find PMC ID in article-id elements
                for aid in article.findall(".//article-id"):
                    if aid.get("pub-id-type") == "pmc" and aid.text:
                        pmc_id = f"PMC{aid.text.strip()}"
                        articles[pmc_id] = etree.tostring(
                            article, encoding="unicode", pretty_print=True
                        )
                        break
        except etree.XMLSyntaxError as e:
            log.warning(f"XML parse error splitting articles: {e}")

        return articles

    # ── Check OA availability ───────────────────────────────────────

    def check_oa_availability(self, pmc_id: str) -> Optional[dict]:
        """
        Check if an article is in the PMC Open Access subset.

        Returns:
            Dict with download URL and license info, or None.
        """
        clean_id = pmc_id.replace("PMC", "").strip()
        params = {"id": f"PMC{clean_id}"}

        try:
            resp = self._request(OA_SERVICE_URL, params)
            root = etree.fromstring(resp.content)

            record = root.find(".//record")
            if record is not None:
                link = record.find(".//link")
                return {
                    "pmc_id": f"PMC{clean_id}",
                    "license": record.get("license", "unknown"),
                    "download_url": link.get("href") if link is not None else None,
                    "format": link.get("format") if link is not None else None,
                }
            return None
        except Exception as e:
            log.warning(f"OA check failed for PMC{clean_id}: {e}")
            return None
