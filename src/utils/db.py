"""
Database connection pooling with psycopg2.
"""
import psycopg2
import psycopg2.pool
import psycopg2.extras
from contextlib import contextmanager
from config.settings import DB_CONFIG
from src.utils.logger import get_logger

log = get_logger("db")

_pool = None


def get_pool(min_conn: int = 2, max_conn: int = 10):
    """Get or create the connection pool."""
    global _pool
    if _pool is None:
        log.info(f"Creating connection pool → {DB_CONFIG['host']}:{DB_CONFIG['port']}/{DB_CONFIG['dbname']}")
        _pool = psycopg2.pool.ThreadedConnectionPool(
            min_conn, max_conn, **DB_CONFIG
        )
    return _pool


@contextmanager
def get_connection():
    """Get a connection from the pool (context manager)."""
    pool = get_pool()
    conn = pool.getconn()
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        pool.putconn(conn)


@contextmanager
def get_cursor(cursor_factory=None):
    """Get a cursor from a pooled connection."""
    with get_connection() as conn:
        kwargs = {}
        if cursor_factory:
            kwargs["cursor_factory"] = cursor_factory
        cur = conn.cursor(**kwargs)
        try:
            yield cur
        finally:
            cur.close()


def execute_sql_file(filepath: str):
    """Execute a SQL file."""
    log.info(f"Executing SQL: {filepath}")
    with open(filepath, "r") as f:
        sql = f.read()
    with get_cursor() as cur:
        cur.execute(sql)
    log.info(f"SQL executed successfully: {filepath}")


def close_pool():
    """Close all connections in the pool."""
    global _pool
    if _pool:
        _pool.closeall()
        _pool = None
        log.info("Connection pool closed")
