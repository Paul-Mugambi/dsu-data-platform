"""
Central configuration — loads from .env file.
"""
import os
from pathlib import Path
from dotenv import load_dotenv

# Load .env from project root
PROJECT_ROOT = Path(__file__).parent.parent
load_dotenv(PROJECT_ROOT / ".env")


# ── NCBI / PubMed API ──────────────────────────────────────────────
NCBI_API_KEY = os.getenv("NCBI_API_KEY", "")
NCBI_EMAIL = os.getenv("NCBI_EMAIL", "")
NCBI_TOOL_NAME = os.getenv("NCBI_TOOL_NAME", "technopolis_pubmed_etl")

EUTILS_BASE = "https://eutils.ncbi.nlm.nih.gov/entrez/eutils"
ESEARCH_URL = f"{EUTILS_BASE}/esearch.fcgi"
EFETCH_URL = f"{EUTILS_BASE}/efetch.fcgi"

# ── PostgreSQL ──────────────────────────────────────────────────────
DB_CONFIG = {
    "host": os.getenv("DB_HOST", "localhost"),
    "port": int(os.getenv("DB_PORT", 5432)),
    "dbname": os.getenv("DB_NAME", "pubmed_db"),
    "user": os.getenv("DB_USER", ""),
    "password": os.getenv("DB_PASSWORD", ""),
    "sslmode": os.getenv("DB_SSLMODE", "prefer"),
}

# ── Pipeline Settings ───────────────────────────────────────────────
FETCH_BATCH_SIZE = int(os.getenv("FETCH_BATCH_SIZE", 10000))
FETCH_DELAY = (
    float(os.getenv("FETCH_DELAY_WITH_KEY", 0.11))
    if NCBI_API_KEY
    else float(os.getenv("FETCH_DELAY_WITHOUT_KEY", 0.35))
)
DATE_WINDOW_MONTHS = int(os.getenv("DATE_WINDOW_MONTHS", 6))
LOAD_BATCH_SIZE = int(os.getenv("LOAD_BATCH_SIZE", 5000))

# ── Paths ───────────────────────────────────────────────────────────
RAW_XML_DIR = PROJECT_ROOT / os.getenv("RAW_XML_DIR", "data/raw_xml")
STAGING_DIR = PROJECT_ROOT / os.getenv("STAGING_DIR", "data/staging")
LOG_DIR = PROJECT_ROOT / os.getenv("LOG_DIR", "logs")

LOG_LEVEL = os.getenv("LOG_LEVEL", "INFO")

# Ensure directories exist
for d in [RAW_XML_DIR, STAGING_DIR, LOG_DIR]:
    d.mkdir(parents=True, exist_ok=True)
