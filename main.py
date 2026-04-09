#!/usr/bin/env python3
"""
PubMed ETL Pipeline — Main Entry Point

Usage:
    # Full pipeline: harvest + parse + load
    python main.py --mode full --query "cancer immunotherapy"

    # Full pipeline with date windowing (for large datasets)
    python main.py --mode full --query "clinical trial" --start-year 2015 --end-year 2024

    # Harvest only: download XML to disk
    python main.py --mode harvest-only --query "cancer immunotherapy"

    # Load only: parse existing XML files and load into DB
    python main.py --mode load-only

    # Incremental: fetch new/modified records from last N days
    python main.py --mode incremental --query "cancer immunotherapy" --days 7
"""
import argparse
import sys
from pathlib import Path
from datetime import date, timedelta

from config.settings import RAW_XML_DIR, LOAD_BATCH_SIZE
from src.harvester.pubmed_client import PubMedClient
from src.harvester.batch_fetcher import BatchFetcher
from src.parser.xml_parser import parse_xml_file
from src.loader.staging_loader import StagingLoader
from src.loader.production_loader import ProductionLoader
from src.utils.job_tracker import JobTracker
from src.utils.db import close_pool
from src.utils.logger import get_logger

log = get_logger("main")


def run_full(args):
    """Full pipeline: harvest → parse → stage → load."""
    log.info("=" * 60)
    log.info("FULL PIPELINE")
    log.info(f"Query: {args.query}")
    log.info("=" * 60)

    # Step 1: Harvest
    client = PubMedClient()
    fetcher = BatchFetcher(client)
    job_id = fetcher.harvest(
        query=args.query,
        start_year=args.start_year,
        end_year=args.end_year,
    )

    if job_id < 0:
        log.error("Harvest returned no results. Exiting.")
        return

    # Step 2: Parse and load
    _parse_and_load(job_id)


def run_harvest_only(args):
    """Download XML to disk only."""
    log.info("=" * 60)
    log.info("HARVEST ONLY")
    log.info(f"Query: {args.query}")
    log.info("=" * 60)

    client = PubMedClient()
    fetcher = BatchFetcher(client)
    job_id = fetcher.harvest(
        query=args.query,
        start_year=args.start_year,
        end_year=args.end_year,
    )
    log.info(f"Harvest complete. XML files in: {RAW_XML_DIR}")
    log.info(f"Run 'python main.py --mode load-only' to load into database")


def run_load_only(args):
    """Parse existing XML files and load into database."""
    log.info("=" * 60)
    log.info("LOAD ONLY")
    log.info("=" * 60)

    # Find the latest job or create a new one
    last_job = JobTracker.get_last_job()
    if last_job and last_job["status"] == "completed":
        job_id = last_job["job_id"]
        log.info(f"Resuming from job #{job_id}")
    else:
        job_id = JobTracker.create_harvest_job("load-only", total_count=0)

    _parse_and_load(job_id)


def run_incremental(args):
    """Fetch new/modified records from the last N days."""
    log.info("=" * 60)
    log.info(f"INCREMENTAL UPDATE — last {args.days} days")
    log.info("=" * 60)

    end_date = date.today()
    start_date = end_date - timedelta(days=args.days)

    client = PubMedClient()

    # Use reldate for incremental
    modified_query = f"{args.query} AND {start_date.strftime('%Y/%m/%d')}:{end_date.strftime('%Y/%m/%d')}[mdat]"
    log.info(f"Modified query: {modified_query}")

    fetcher = BatchFetcher(client)
    job_id = fetcher.harvest(query=modified_query)

    if job_id < 0:
        log.info("No new/modified records found.")
        return

    _parse_and_load(job_id)


def _parse_and_load(job_id: int):
    """Parse XML files and load into database (shared logic)."""
    staging = StagingLoader()
    production = ProductionLoader()

    # Find XML files for this job
    xml_files = sorted(RAW_XML_DIR.glob(f"batch_{job_id:04d}_*.xml"))
    if not xml_files:
        # Fall back to all XML files
        xml_files = sorted(RAW_XML_DIR.glob("*.xml"))

    if not xml_files:
        log.warning("No XML files found to process.")
        return

    log.info(f"Processing {len(xml_files)} XML files...")

    # Truncate staging before fresh load
    staging.truncate_staging()

    for xml_file in xml_files:
        batch_id = JobTracker.create_load_batch(job_id, str(xml_file))

        try:
            # Parse XML and accumulate articles
            articles = []
            for article in parse_xml_file(xml_file):
                articles.append(article)

                # Flush to staging in chunks
                if len(articles) >= LOAD_BATCH_SIZE:
                    staging.load_batch(articles, batch_id)
                    articles = []

            # Flush remaining
            if articles:
                staging.load_batch(articles, batch_id)

            # Move from staging → production
            counts = production.load_from_staging(batch_id)
            total_loaded = counts.get("publications", 0)
            JobTracker.complete_load_batch(batch_id, total_loaded)

            # Clear staging for next batch
            staging.truncate_staging()

        except Exception as e:
            JobTracker.fail_load_batch(batch_id, str(e))
            log.error(f"Failed processing {xml_file.name}: {e}")
            raise

    log.info("=" * 60)
    log.info("PIPELINE COMPLETE")
    log.info("=" * 60)


def main():
    parser = argparse.ArgumentParser(
        description="PubMed ETL Pipeline — Technopolis DSU",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python main.py --mode full --query "cancer immunotherapy"
  python main.py --mode full --query "clinical trial" --start-year 2020
  python main.py --mode harvest-only --query "CRISPR"
  python main.py --mode load-only
  python main.py --mode incremental --query "cancer immunotherapy" --days 7
        """,
    )

    parser.add_argument(
        "--mode",
        choices=["full", "harvest-only", "load-only", "incremental"],
        required=True,
        help="Pipeline execution mode",
    )
    parser.add_argument("--query", type=str, help="PubMed search query")
    parser.add_argument("--start-year", type=int, help="Start year for date windowing")
    parser.add_argument("--end-year", type=int, help="End year for date windowing")
    parser.add_argument("--days", type=int, default=7, help="Days back for incremental mode")

    args = parser.parse_args()

    # Validate
    if args.mode in ("full", "harvest-only", "incremental") and not args.query:
        parser.error(f"--query is required for --mode {args.mode}")

    try:
        if args.mode == "full":
            run_full(args)
        elif args.mode == "harvest-only":
            run_harvest_only(args)
        elif args.mode == "load-only":
            run_load_only(args)
        elif args.mode == "incremental":
            run_incremental(args)
    except KeyboardInterrupt:
        log.info("Pipeline interrupted by user")
        sys.exit(1)
    except Exception as e:
        log.error(f"Pipeline failed: {e}", exc_info=True)
        sys.exit(1)
    finally:
        close_pool()


if __name__ == "__main__":
    main()
