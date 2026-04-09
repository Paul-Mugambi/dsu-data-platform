"""
Batch download manager with date windowing for large result sets.
Dumps raw XML to disk for fault-tolerant processing.
"""
import os
from pathlib import Path
from datetime import date, timedelta
from dateutil.relativedelta import relativedelta
from dateutil.parser import parse as parse_date
from typing import List, Tuple, Optional
from config.settings import RAW_XML_DIR, DATE_WINDOW_MONTHS, FETCH_BATCH_SIZE
from src.harvester.pubmed_client import PubMedClient
from src.utils.job_tracker import JobTracker
from src.utils.logger import get_logger

log = get_logger("batch_fetcher")


class BatchFetcher:
    """
    Manages large-scale PubMed downloads.

    Strategy:
    1. If total results < 100K → single query with history server
    2. If total results >= 100K → split into date windows
    3. Each batch of XML is saved to disk before processing
    """

    def __init__(self, client: PubMedClient = None):
        self.client = client or PubMedClient()

    def generate_date_windows(
        self,
        start_year: int,
        end_year: int = None,
        window_months: int = None,
    ) -> List[Tuple[str, str]]:
        """
        Generate date windows for splitting large queries.

        Returns:
            List of (mindate, maxdate) tuples in YYYY/MM/DD format.
        """
        window_months = window_months or DATE_WINDOW_MONTHS
        end_year = end_year or date.today().year

        windows = []
        current = date(start_year, 1, 1)
        end = date(end_year, 12, 31)

        while current <= end:
            window_end = current + relativedelta(months=window_months) - timedelta(days=1)
            if window_end > end:
                window_end = end
            windows.append((
                current.strftime("%Y/%m/%d"),
                window_end.strftime("%Y/%m/%d"),
            ))
            current = current + relativedelta(months=window_months)

        log.info(f"Generated {len(windows)} date windows: {start_year}–{end_year}")
        return windows

    def harvest(
        self,
        query: str,
        start_year: Optional[int] = None,
        end_year: Optional[int] = None,
        output_dir: Path = None,
    ) -> int:
        """
        Full harvest pipeline: search → batch fetch → save to disk.

        Returns:
            job_id from the tracker.
        """
        output_dir = output_dir or RAW_XML_DIR

        # Step 1: Get total count
        total = self.client.get_result_count(query)
        log.info(f"Total results for query: {total:,}")

        if total == 0:
            log.warning("No results found. Check your query.")
            return -1

        # Step 2: Decide strategy
        if total < 100_000 and not start_year:
            # Single query — history server handles it
            return self._harvest_single(query, total, output_dir)
        else:
            # Date windowing
            sy = start_year or 1900
            ey = end_year or date.today().year
            return self._harvest_windowed(query, sy, ey, output_dir)

    def _harvest_single(self, query: str, total: int, output_dir: Path) -> int:
        """Harvest using a single ESearch + batched EFetch."""
        job_id = JobTracker.create_harvest_job(query, total_count=total)

        try:
            search = self.client.esearch(query, use_history=True)
            web_env = search["web_env"]
            query_key = search["query_key"]
            count = search["count"]

            fetched = 0
            batch_num = 0

            while fetched < count:
                batch_num += 1
                xml_data = self.client.efetch_batch(
                    web_env=web_env,
                    query_key=query_key,
                    retstart=fetched,
                    retmax=FETCH_BATCH_SIZE,
                )

                # Save raw XML to disk
                batch_file = output_dir / f"batch_{job_id:04d}_{batch_num:04d}.xml"
                batch_file.write_text(xml_data, encoding="utf-8")
                log.info(f"Saved {batch_file.name} ({len(xml_data):,} bytes)")

                # Track in DB
                batch_id = JobTracker.create_load_batch(job_id, str(batch_file))
                JobTracker.update_batch_staged(batch_id, min(FETCH_BATCH_SIZE, count - fetched))

                fetched += FETCH_BATCH_SIZE
                JobTracker.update_harvest_progress(job_id, min(fetched, count))

            JobTracker.complete_harvest_job(job_id)
            log.info(f"Harvest complete: {count:,} records in {batch_num} batches")
            return job_id

        except Exception as e:
            JobTracker.fail_harvest_job(job_id, str(e))
            raise

    def _resolve_windows(
        self, query: str, windows: List[Tuple[str, str]]
    ) -> List[Tuple[str, str, int]]:
        """
        Resolve date windows to sub-windows each with <= FETCH_BATCH_SIZE results.

        NCBI's history server rejects retstart >= FETCH_BATCH_SIZE, so we split
        any window that's too large rather than paginating within it.

        Returns:
            List of (mindate, maxdate, count) tuples, each with count <= FETCH_BATCH_SIZE.
        """
        resolved = []
        for mindate, maxdate in windows:
            count = self.client.esearch(query, date_from=mindate, date_to=maxdate)["count"]
            if count == 0:
                continue
            if count <= FETCH_BATCH_SIZE:
                resolved.append((mindate, maxdate, count))
            else:
                sub_start = parse_date(mindate.replace("/", "-")).date()
                sub_end = parse_date(maxdate.replace("/", "-")).date()
                delta_days = (sub_end - sub_start).days

                # Can't split further — accept as-is (EFetch via WebEnv handles it)
                if delta_days == 0:
                    log.warning(f"  Single-day window {mindate} has {count:,} results, accepting as-is")
                    resolved.append((mindate, maxdate, count))
                    continue

                # Choose split granularity based on window size
                if delta_days > 31:
                    log.info(f"  Window {mindate}->{maxdate} has {count:,} results, splitting by month")
                    sub_windows = []
                    cur = sub_start
                    while cur <= sub_end:
                        nxt = (cur + relativedelta(months=1)) - timedelta(days=1)
                        if nxt > sub_end:
                            nxt = sub_end
                        sub_windows.append((cur.strftime("%Y/%m/%d"), nxt.strftime("%Y/%m/%d")))
                        cur = cur + relativedelta(months=1)
                elif delta_days > 7:
                    log.info(f"  Window {mindate}->{maxdate} has {count:,} results, splitting by week")
                    sub_windows = []
                    cur = sub_start
                    while cur <= sub_end:
                        nxt = cur + timedelta(days=6)
                        if nxt > sub_end:
                            nxt = sub_end
                        sub_windows.append((cur.strftime("%Y/%m/%d"), nxt.strftime("%Y/%m/%d")))
                        cur = cur + timedelta(days=7)
                else:
                    log.info(f"  Window {mindate}->{maxdate} has {count:,} results, splitting by day")
                    sub_windows = []
                    cur = sub_start
                    while cur <= sub_end:
                        sub_windows.append((cur.strftime("%Y/%m/%d"), cur.strftime("%Y/%m/%d")))
                        cur = cur + timedelta(days=1)

                resolved.extend(self._resolve_windows(query, sub_windows))
        return resolved

    def _harvest_windowed(
        self, query: str, start_year: int, end_year: int, output_dir: Path
    ) -> int:
        """Harvest using date windows for very large result sets."""
        job_id = JobTracker.create_harvest_job(
            query, date_from=date(start_year, 1, 1), date_to=date(end_year, 12, 31)
        )

        try:
            coarse_windows = self.generate_date_windows(start_year, end_year)
            windows = self._resolve_windows(query, coarse_windows)
            log.info(f"Resolved to {len(windows)} fetch windows (each <= {FETCH_BATCH_SIZE:,} records)")

            total_fetched = 0
            batch_num = 0

            for i, (mindate, maxdate, window_count) in enumerate(windows, 1):
                log.info(f"Window {i}/{len(windows)}: {mindate} -> {maxdate} ({window_count:,} records)")

                search = self.client.esearch(
                    query, date_from=mindate, date_to=maxdate, use_history=True
                )
                web_env = search["web_env"]
                query_key = search["query_key"]

                batch_num += 1
                xml_data = self.client.efetch_batch(
                    web_env=web_env,
                    query_key=query_key,
                    retstart=0,
                    retmax=FETCH_BATCH_SIZE,
                )

                batch_file = output_dir / f"batch_{job_id:04d}_{batch_num:04d}.xml"
                batch_file.write_text(xml_data, encoding="utf-8")
                log.info(f"  Saved {batch_file.name} ({len(xml_data):,} bytes)")

                batch_id = JobTracker.create_load_batch(job_id, str(batch_file))
                JobTracker.update_batch_staged(batch_id, window_count)

                total_fetched += window_count
                JobTracker.update_harvest_progress(job_id, total_fetched)

            JobTracker.complete_harvest_job(job_id)
            log.info(f"Windowed harvest complete: {total_fetched:,} records in {batch_num} batches")
            return job_id

        except Exception as e:
            JobTracker.fail_harvest_job(job_id, str(e))
            raise
