"""
PubMed E-utilities API client.
Handles authentication, rate limiting, and history server.
"""
import time
import requests
from typing import Optional, Tuple
from config.settings import (
    NCBI_API_KEY, NCBI_EMAIL, NCBI_TOOL_NAME,
    ESEARCH_URL, EFETCH_URL, FETCH_DELAY, FETCH_BATCH_SIZE,
)
from src.utils.logger import get_logger

log = get_logger("pubmed_client")


class PubMedClient:
    """Client for NCBI E-utilities API."""

    def __init__(self):
        self.session = requests.Session()
        self.session.headers.update({"Accept": "application/xml"})

        # Base params sent with every request
        self.base_params = {
            "tool": NCBI_TOOL_NAME,
            "email": NCBI_EMAIL,
        }
        if NCBI_API_KEY:
            self.base_params["api_key"] = NCBI_API_KEY
            log.info("Using NCBI API key (10 req/sec limit)")
        else:
            log.warning("No NCBI API key — limited to 3 req/sec")

        self._last_request_time = 0

    def _rate_limit(self):
        """Enforce rate limiting between requests."""
        elapsed = time.time() - self._last_request_time
        if elapsed < FETCH_DELAY:
            time.sleep(FETCH_DELAY - elapsed)
        self._last_request_time = time.time()

    def _request(self, url: str, params: dict, retries: int = 3) -> requests.Response:
        """Make a rate-limited request with retries."""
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
                    wait = 2 ** attempt
                    log.info(f"Retrying in {wait}s...")
                    time.sleep(wait)
                else:
                    raise

    # ── ESearch ─────────────────────────────────────────────────────

    def esearch(
        self,
        query: str,
        date_from: Optional[str] = None,
        date_to: Optional[str] = None,
        use_history: bool = True,
    ) -> dict:
        """
        Search PubMed and return result metadata.

        Returns:
            dict with keys: count, web_env, query_key
        """
        params = {
            "db": "pubmed",
            "term": query,
            "retmax": 0,  # We only need count + history tokens
            "usehistory": "y" if use_history else "n",
            "retmode": "json",
        }
        if date_from:
            params["mindate"] = date_from
        if date_to:
            params["maxdate"] = date_to
        if date_from or date_to:
            params["datetype"] = "pdat"  # publication date

        resp = self._request(ESEARCH_URL, params)
        data = resp.json()
        result = data.get("esearchresult", {})

        info = {
            "count": int(result.get("count", 0)),
            "web_env": result.get("webenv"),
            "query_key": result.get("querykey"),
        }

        log.info(
            f"ESearch: '{query}' → {info['count']:,} results "
            f"(WebEnv: {info['web_env'][:20]}...)"
        )
        return info

    # ── EFetch ──────────────────────────────────────────────────────

    def efetch_batch(
        self,
        web_env: str,
        query_key: str,
        retstart: int = 0,
        retmax: int = None,
    ) -> str:
        """
        Fetch a batch of records using history server tokens.

        Returns:
            Raw XML string of PubMed records.
        """
        retmax = retmax or FETCH_BATCH_SIZE

        params = {
            "db": "pubmed",
            "WebEnv": web_env,
            "query_key": query_key,
            "retstart": retstart,
            "retmax": retmax,
            "retmode": "xml",
            "rettype": "full",
        }

        log.info(f"EFetch: records {retstart:,}–{retstart + retmax:,}")
        resp = self._request(EFETCH_URL, params)
        return resp.text

    # ── Convenience ─────────────────────────────────────────────────

    def get_result_count(self, query: str) -> int:
        """Quick count of results for a query."""
        params = {
            "db": "pubmed",
            "term": query,
            "retmax": 0,
            "retmode": "json",
        }
        resp = self._request(ESEARCH_URL, params)
        return int(resp.json()["esearchresult"]["count"])
