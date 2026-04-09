"""
NCBI Bookshelf Client & Pipeline

Fetches books, chapters, and reports from NCBI Bookshelf.

Bookshelf uses the same E-utilities API as PubMed but with db=books.
The full text is available via the Books API.

Usage:
    python -m src.bookshelf.bookshelf_pipeline --query "malaria" --limit 50
    python -m src.bookshelf.bookshelf_pipeline --book-id NBK12345
    python -m src.bookshelf.bookshelf_pipeline --collection gene
"""
import argparse
import time
import requests
from typing import Optional, Dict, List, Any
from lxml import etree
from config.settings import (
    NCBI_API_KEY, NCBI_EMAIL, NCBI_TOOL_NAME,
    EUTILS_BASE, FETCH_DELAY,
)
from src.utils.db import get_connection, get_cursor
from src.utils.logger import get_logger

log = get_logger("bookshelf")

ESEARCH_URL = f"{EUTILS_BASE}/esearch.fcgi"
EFETCH_URL = f"{EUTILS_BASE}/efetch.fcgi"
BOOKSHELF_URL = "https://www.ncbi.nlm.nih.gov/books"


class BookshelfClient:
    """Client for NCBI Bookshelf API."""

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
        elapsed = time.time() - self._last_request_time
        if elapsed < FETCH_DELAY:
            time.sleep(FETCH_DELAY - elapsed)
        self._last_request_time = time.time()

    def _request(self, url: str, params: dict, retries: int = 3) -> requests.Response:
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

    def search_books(self, query: str, max_results: int = 100) -> dict:
        """Search Bookshelf and return IDs with history server."""
        params = {
            "db": "books",
            "term": query,
            "retmax": max_results,
            "usehistory": "y",
            "retmode": "json",
        }
        resp = self._request(ESEARCH_URL, params)
        data = resp.json().get("esearchresult", {})

        result = {
            "count": int(data.get("count", 0)),
            "ids": data.get("idlist", []),
            "web_env": data.get("webenv"),
            "query_key": data.get("querykey"),
        }
        log.info(f"Bookshelf search: '{query}' → {result['count']} results")
        return result

    def fetch_book_xml(self, book_id: str) -> Optional[str]:
        """Fetch a single book's XML from Bookshelf."""
        params = {
            "db": "books",
            "id": book_id,
            "retmode": "xml",
        }
        try:
            resp = self._request(EFETCH_URL, params)
            return resp.text
        except Exception as e:
            log.error(f"Failed to fetch book {book_id}: {e}")
            return None

    def fetch_batch_xml(self, web_env: str, query_key: str,
                         retstart: int = 0, retmax: int = 20) -> Optional[str]:
        """Fetch a batch of books using history server."""
        params = {
            "db": "books",
            "WebEnv": web_env,
            "query_key": query_key,
            "retstart": retstart,
            "retmax": retmax,
            "retmode": "xml",
        }
        try:
            resp = self._request(EFETCH_URL, params)
            return resp.text
        except Exception as e:
            log.error(f"Batch fetch failed: {e}")
            return None


def parse_book_xml(xml_text: str) -> List[Dict[str, Any]]:
    """
    Parse Bookshelf XML into structured book records.

    Returns list of book dicts, each containing:
        book, chapters, authors, mesh_terms, references
    """
    books = []

    try:
        root = etree.fromstring(xml_text.encode("utf-8"))
    except etree.XMLSyntaxError:
        try:
            root = etree.fromstring(
                b"<root>" + xml_text.encode("utf-8") + b"</root>"
            )
        except Exception as e:
            log.error(f"XML parse error: {e}")
            return []

    # Find book elements (various possible structures)
    for book_elem in root.findall(".//Book") or root.findall(".//BookDocument"):
        try:
            book = _parse_single_book(book_elem)
            if book:
                books.append(book)
        except Exception as e:
            log.warning(f"Error parsing book element: {e}")

    return books


def _text(elem, path, default=None):
    el = elem.find(path)
    return el.text.strip() if el is not None and el.text else default


def _parse_single_book(elem) -> Optional[Dict]:
    """Parse a single book element."""
    book_id = _text(elem, ".//BookId") or _text(elem, ".//Bookshelfid")
    title = _text(elem, ".//BookTitle") or _text(elem, ".//Title")

    if not book_id and not title:
        return None

    # Generate book_id if missing
    if not book_id:
        book_id = f"BOOK_{hash(title) % 100000:05d}"

    # Parse PMID if present
    pmid = None
    pmid_text = _text(elem, ".//PMID")
    if pmid_text and pmid_text.isdigit():
        pmid = int(pmid_text)

    # Publication date
    pub_year = None
    year_text = _text(elem, ".//PubDate/Year") or _text(elem, ".//Year")
    if year_text and year_text.isdigit():
        pub_year = int(year_text)

    # Determine book type from publication type
    book_type = "book"
    for pt in elem.findall(".//PublicationType"):
        if pt.text:
            pt_lower = pt.text.lower()
            if "guideline" in pt_lower:
                book_type = "guideline"
            elif "report" in pt_lower:
                book_type = "report"
            elif "review" in pt_lower:
                book_type = "review"
            elif "database" in pt_lower:
                book_type = "database"
            elif "proceeding" in pt_lower:
                book_type = "proceedings"

    book = {
        "book_id": book_id,
        "pmid": pmid,
        "title": title,
        "subtitle": _text(elem, ".//Subtitle"),
        "edition": _text(elem, ".//Edition"),
        "publisher": _text(elem, ".//Publisher/PublisherName"),
        "publisher_location": _text(elem, ".//Publisher/PublisherLocation"),
        "pub_year": pub_year,
        "isbn": _text(elem, ".//Isbn"),
        "language": _text(elem, ".//Language") or "eng",
        "copyright": _text(elem, ".//Copyright"),
        "book_type": book_type,
        "abstract": None,
        "bookshelf_url": f"{BOOKSHELF_URL}/{book_id}/" if book_id else None,
    }

    # Abstract
    abs_parts = []
    for abs_text in elem.findall(".//Abstract/AbstractText"):
        text = etree.tostring(abs_text, method="text", encoding="unicode").strip()
        if text:
            label = abs_text.get("Label", "")
            abs_parts.append(f"{label}: {text}" if label else text)
    book["abstract"] = "\n".join(abs_parts) if abs_parts else None

    # Authors
    authors = []
    for auth_list in elem.findall(".//AuthorList"):
        role_type = auth_list.get("Type", "authors").lower()
        role = "editor" if "editor" in role_type else "author"

        for i, auth in enumerate(auth_list.findall("Author"), 1):
            authors.append({
                "book_id": book_id,
                "chapter_id": None,
                "last_name": _text(auth, "LastName"),
                "fore_name": _text(auth, "ForeName"),
                "initials": _text(auth, "Initials"),
                "role": role,
                "author_order": i,
                "affiliation": _text(auth, ".//Affiliation"),
            })

    # MeSH terms
    mesh_terms = []
    for heading in elem.findall(".//MeshHeading"):
        descriptor = heading.find("DescriptorName")
        if descriptor is not None and descriptor.text:
            mesh_terms.append({
                "book_id": book_id,
                "chapter_id": None,
                "descriptor_ui": descriptor.get("UI"),
                "descriptor_name": descriptor.text,
                "qualifier_ui": None,
                "qualifier_name": None,
                "is_major_topic": descriptor.get("MajorTopicYN") == "Y",
            })

    # Chapters/sections
    chapters = []
    for i, sec in enumerate(elem.findall(".//Section") or elem.findall(".//Chapter"), 1):
        sec_id = _text(sec, ".//SectionId") or f"{book_id}_ch{i:03d}"
        sec_title = _text(sec, ".//SectionTitle") or _text(sec, ".//Title") or f"Chapter {i}"

        sec_text_parts = []
        for p in sec.findall(".//p") or sec.findall(".//Para"):
            p_text = etree.tostring(p, method="text", encoding="unicode").strip()
            if p_text:
                sec_text_parts.append(p_text)

        chapters.append({
            "chapter_id": sec_id,
            "book_id": book_id,
            "pmid": None,
            "title": sec_title,
            "chapter_number": str(i),
            "chapter_order": i,
            "full_text": "\n".join(sec_text_parts) if sec_text_parts else None,
            "doi": None,
        })

    return {
        "book": book,
        "authors": authors,
        "mesh_terms": mesh_terms,
        "chapters": chapters,
        "references": [],
    }


class BookshelfPipeline:
    """End-to-end pipeline for fetching and loading Bookshelf data."""

    def __init__(self):
        self.client = BookshelfClient()
        self.stats = {"books": 0, "chapters": 0, "authors": 0, "mesh": 0}

    def run_search(self, query: str, limit: int = 50):
        """Search, fetch, parse, and load books."""
        log.info(f"Bookshelf pipeline: '{query}' (limit {limit})")

        search = self.client.search_books(query, max_results=limit)
        if search["count"] == 0:
            log.info("No results found")
            return

        # Fetch in batches of 20
        batch_size = 20
        all_books = []

        for start in range(0, min(limit, search["count"]), batch_size):
            xml = self.client.fetch_batch_xml(
                search["web_env"], search["query_key"],
                retstart=start, retmax=batch_size
            )
            if xml:
                parsed = parse_book_xml(xml)
                all_books.extend(parsed)
                log.info(f"Fetched batch {start // batch_size + 1}: {len(parsed)} books")

        if all_books:
            self._load_to_database(all_books)

    def run_single(self, book_id: str):
        """Fetch and load a single book."""
        xml = self.client.fetch_book_xml(book_id)
        if xml:
            parsed = parse_book_xml(xml)
            if parsed:
                self._load_to_database(parsed)

    def _load_to_database(self, books: List[Dict]):
        """Load parsed books into PostgreSQL."""
        log.info(f"Loading {len(books)} books into database...")

        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")

                for book_data in books:
                    b = book_data["book"]

                    # Insert book
                    cur.execute("""
                        INSERT INTO books (
                            book_id, pmid, title, subtitle, edition,
                            publisher, publisher_location, pub_year,
                            isbn, language, copyright, book_type,
                            abstract, bookshelf_url
                        ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
                        ON CONFLICT (book_id) DO UPDATE SET
                            title = EXCLUDED.title,
                            abstract = EXCLUDED.abstract,
                            updated_at = NOW()
                    """, (
                        b["book_id"], b["pmid"], b["title"], b["subtitle"],
                        b["edition"], b["publisher"], b["publisher_location"],
                        b["pub_year"], b["isbn"], b["language"],
                        b["copyright"], b["book_type"], b["abstract"],
                        b["bookshelf_url"],
                    ))
                    self.stats["books"] += 1

                    # Insert chapters
                    for ch in book_data["chapters"]:
                        cur.execute("""
                            INSERT INTO book_chapters (
                                chapter_id, book_id, pmid, title,
                                chapter_number, chapter_order, full_text, doi
                            ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)
                            ON CONFLICT (chapter_id) DO UPDATE SET
                                title = EXCLUDED.title,
                                full_text = EXCLUDED.full_text
                        """, (
                            ch["chapter_id"], ch["book_id"], ch["pmid"],
                            ch["title"], ch["chapter_number"],
                            ch["chapter_order"], ch["full_text"], ch["doi"],
                        ))
                        self.stats["chapters"] += 1

                    # Insert authors
                    for auth in book_data["authors"]:
                        cur.execute("""
                            INSERT INTO book_authors (
                                book_id, chapter_id, last_name, fore_name,
                                initials, role, author_order, affiliation
                            ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)
                        """, (
                            auth["book_id"], auth["chapter_id"],
                            auth["last_name"], auth["fore_name"],
                            auth["initials"], auth["role"],
                            auth["author_order"], auth["affiliation"],
                        ))
                        self.stats["authors"] += 1

                    # Insert MeSH terms
                    for mesh in book_data["mesh_terms"]:
                        cur.execute("""
                            INSERT INTO book_mesh_terms (
                                book_id, chapter_id, descriptor_ui,
                                descriptor_name, qualifier_ui,
                                qualifier_name, is_major_topic
                            ) VALUES (%s,%s,%s,%s,%s,%s,%s)
                        """, (
                            mesh["book_id"], mesh["chapter_id"],
                            mesh["descriptor_ui"], mesh["descriptor_name"],
                            mesh["qualifier_ui"], mesh["qualifier_name"],
                            mesh["is_major_topic"],
                        ))
                        self.stats["mesh"] += 1

        log.info("Bookshelf load complete:")
        log.info(f"  Books:    {self.stats['books']}")
        log.info(f"  Chapters: {self.stats['chapters']}")
        log.info(f"  Authors:  {self.stats['authors']}")
        log.info(f"  MeSH:     {self.stats['mesh']}")


def main():
    parser = argparse.ArgumentParser(description="NCBI Bookshelf Pipeline")
    parser.add_argument("--query", type=str, help="Search query for Bookshelf")
    parser.add_argument("--book-id", type=str, help="Specific book ID to fetch")
    parser.add_argument("--limit", type=int, default=50, help="Max books to fetch")

    args = parser.parse_args()
    pipeline = BookshelfPipeline()

    if args.book_id:
        pipeline.run_single(args.book_id)
    elif args.query:
        pipeline.run_search(args.query, limit=args.limit)
    else:
        log.error("Provide --query or --book-id")


if __name__ == "__main__":
    main()
