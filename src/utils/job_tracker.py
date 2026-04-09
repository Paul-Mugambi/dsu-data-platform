"""
Track harvest and load job state in PostgreSQL.
Enables resumable, fault-tolerant pipeline execution.
"""
from datetime import datetime
from src.utils.db import get_cursor
from src.utils.logger import get_logger

log = get_logger("job_tracker")


class JobTracker:
    """Track ETL pipeline jobs for resumability."""

    # ── Harvest Jobs ────────────────────────────────────────────────

    @staticmethod
    def create_harvest_job(query_string: str, date_from=None, date_to=None, total_count=None) -> int:
        """Create a new harvest job and return job_id."""
        with get_cursor() as cur:
            cur.execute("""
                INSERT INTO pubmed.harvest_jobs (query_string, date_from, date_to, total_count, status, started_at)
                VALUES (%s, %s, %s, %s, 'running', NOW())
                RETURNING job_id
            """, (query_string, date_from, date_to, total_count))
            job_id = cur.fetchone()[0]
        log.info(f"Created harvest job #{job_id}: {query_string}")
        return job_id

    @staticmethod
    def update_harvest_progress(job_id: int, records_fetched: int):
        """Update fetched record count."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.harvest_jobs
                SET records_fetched = %s
                WHERE job_id = %s
            """, (records_fetched, job_id))

    @staticmethod
    def complete_harvest_job(job_id: int):
        """Mark harvest job as completed."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.harvest_jobs
                SET status = 'completed', completed_at = NOW()
                WHERE job_id = %s
            """, (job_id,))
        log.info(f"Harvest job #{job_id} completed")

    @staticmethod
    def fail_harvest_job(job_id: int, error: str):
        """Mark harvest job as failed."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.harvest_jobs
                SET status = 'failed', error_message = %s, completed_at = NOW()
                WHERE job_id = %s
            """, (error, job_id))
        log.error(f"Harvest job #{job_id} failed: {error}")

    # ── Load Batches ────────────────────────────────────────────────

    @staticmethod
    def create_load_batch(job_id: int, batch_file: str) -> int:
        """Create a new load batch and return batch_id."""
        with get_cursor() as cur:
            cur.execute("""
                INSERT INTO pubmed.load_batches (job_id, batch_file, status, started_at)
                VALUES (%s, %s, 'staging', NOW())
                RETURNING batch_id
            """, (job_id, batch_file))
            batch_id = cur.fetchone()[0]
        return batch_id

    @staticmethod
    def update_batch_staged(batch_id: int, records_staged: int):
        """Mark batch as staged."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.load_batches
                SET status = 'staged', records_staged = %s
                WHERE batch_id = %s
            """, (records_staged, batch_id))

    @staticmethod
    def complete_load_batch(batch_id: int, records_loaded: int):
        """Mark load batch as completed."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.load_batches
                SET status = 'loaded', records_loaded = %s, completed_at = NOW()
                WHERE batch_id = %s
            """, (records_loaded, batch_id))

    @staticmethod
    def fail_load_batch(batch_id: int, error: str):
        """Mark load batch as failed."""
        with get_cursor() as cur:
            cur.execute("""
                UPDATE pubmed.load_batches
                SET status = 'failed', error_message = %s, completed_at = NOW()
                WHERE batch_id = %s
            """, (error, batch_id))

    # ── Queries ─────────────────────────────────────────────────────

    @staticmethod
    def get_pending_batches(job_id: int) -> list:
        """Get batches that haven't been loaded yet (for resume)."""
        with get_cursor() as cur:
            cur.execute("""
                SELECT batch_id, batch_file, status
                FROM pubmed.load_batches
                WHERE job_id = %s AND status NOT IN ('loaded')
                ORDER BY batch_id
            """, (job_id,))
            return cur.fetchall()

    @staticmethod
    def get_last_job() -> dict:
        """Get the most recent harvest job."""
        with get_cursor() as cur:
            cur.execute("""
                SELECT job_id, query_string, status, records_fetched, total_count
                FROM pubmed.harvest_jobs
                ORDER BY created_at DESC
                LIMIT 1
            """)
            row = cur.fetchone()
            if row:
                return {
                    "job_id": row[0],
                    "query_string": row[1],
                    "status": row[2],
                    "records_fetched": row[3],
                    "total_count": row[4],
                }
            return None
