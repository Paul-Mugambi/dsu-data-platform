#!/bin/bash
# =============================================================================
# DSU Data Snapshot Export
# Exports a subset of the central DB for a data scientist's RG
#
# Usage:
#   ./export_snapshot.sh \
#     --name    "florence" \
#     --schemas "pubmed,openalex" \
#     --from    "2021-01-01" \
#     --to      "2026-12-31" \
#     --output  "/path/to/output"
#
# Requirements: pg_dump, psql, Docker running with pubmed_db container
# =============================================================================

set -e

# ── Defaults ──────────────────────────────────────────────────────────────────
DB_HOST="localhost"
DB_PORT="5432"
DB_NAME="pubmed_db"
DB_USER="datalake"
OUTPUT_DIR="./snapshots"
DATE_FROM=""
DATE_TO=""
DS_NAME=""
SCHEMAS=""

# ── Parse arguments ───────────────────────────────────────────────────────────
while [[ "$#" -gt 0 ]]; do
    case $1 in
        --name)    DS_NAME="$2";    shift ;;
        --schemas) SCHEMAS="$2";    shift ;;
        --from)    DATE_FROM="$2";  shift ;;
        --to)      DATE_TO="$2";    shift ;;
        --output)  OUTPUT_DIR="$2"; shift ;;
        *) echo "Unknown parameter: $1"; exit 1 ;;
    esac
    shift
done

# ── Validate ──────────────────────────────────────────────────────────────────
if [[ -z "$DS_NAME" || -z "$SCHEMAS" ]]; then
    echo "ERROR: --name and --schemas are required"
    echo "Example: ./export_snapshot.sh --name florence --schemas pubmed,openalex --from 2021-01-01 --to 2026-12-31"
    exit 1
fi

# ── Setup ─────────────────────────────────────────────────────────────────────
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
SNAPSHOT_NAME="${DS_NAME}_${TIMESTAMP}"
SNAPSHOT_DIR="${OUTPUT_DIR}/${SNAPSHOT_NAME}"
SNAPSHOT_FILE="${SNAPSHOT_DIR}/${SNAPSHOT_NAME}.sql"
META_FILE="${SNAPSHOT_DIR}/metadata.txt"

mkdir -p "$SNAPSHOT_DIR"

echo "============================================================"
echo "DSU Snapshot Export"
echo "============================================================"
echo "Data scientist : $DS_NAME"
echo "Schemas        : $SCHEMAS"
echo "Date from      : ${DATE_FROM:-all}"
echo "Date to        : ${DATE_TO:-all}"
echo "Output         : $SNAPSHOT_FILE"
echo "============================================================"

# ── Write metadata file ───────────────────────────────────────────────────────
cat > "$META_FILE" <<EOF
DSU Data Snapshot
=================
Data scientist : $DS_NAME
Schemas        : $SCHEMAS
Date from      : ${DATE_FROM:-all}
Date to        : ${DATE_TO:-all}
Exported by    : $(whoami)
Exported at    : $(date)
Source DB      : $DB_NAME @ $DB_HOST:$DB_PORT
Snapshot file  : $SNAPSHOT_FILE

Instructions
============
1. Create a new PostgreSQL database in your Azure RG
2. Run: psql -h <your-host> -U <your-user> -d <your-db> < ${SNAPSHOT_NAME}.sql
3. Use the connection string provided by DSU
4. Do not share this snapshot or connection string externally

This snapshot expires: $(date -d '+6 months' '+%Y-%m-%d' 2>/dev/null || date -v +6m '+%Y-%m-%d')
For a refresh contact: paul.mugambi@technopolisgroup.com
EOF

# ── Apply date filter if provided ─────────────────────────────────────────────
DATE_FILTER_SQL=""
if [[ -n "$DATE_FROM" && -n "$DATE_TO" ]]; then
    echo "Applying date filter: $DATE_FROM to $DATE_TO"

    # Create a temporary filtered view in the DB before dumping
    docker exec pubmed_db psql -U "$DB_USER" -d "$DB_NAME" <<SQL
CREATE SCHEMA IF NOT EXISTS snapshot_tmp;

-- Filtered publications view
CREATE OR REPLACE VIEW snapshot_tmp.publications AS
SELECT * FROM pubmed.publications
WHERE pub_date BETWEEN '$DATE_FROM' AND '$DATE_TO';

-- All related tables filtered by PMID
CREATE OR REPLACE VIEW snapshot_tmp.authors AS
SELECT a.* FROM pubmed.authors a
JOIN snapshot_tmp.publications p ON a.pmid = p.pmid;

CREATE OR REPLACE VIEW snapshot_tmp.mesh_terms AS
SELECT m.* FROM pubmed.mesh_terms m
JOIN snapshot_tmp.publications p ON m.pmid = p.pmid;

CREATE OR REPLACE VIEW snapshot_tmp.publication_types AS
SELECT pt.* FROM pubmed.publication_types pt
JOIN snapshot_tmp.publications p ON pt.pmid = p.pmid;

CREATE OR REPLACE VIEW snapshot_tmp.grants AS
SELECT g.* FROM pubmed.grants g
JOIN snapshot_tmp.publications p ON g.pmid = p.pmid;

CREATE OR REPLACE VIEW snapshot_tmp.article_references AS
SELECT r.* FROM pubmed.article_references r
JOIN snapshot_tmp.publications p ON r.pmid = p.pmid;

CREATE OR REPLACE VIEW snapshot_tmp.openalex_works AS
SELECT ow.* FROM pubmed.openalex_works ow
JOIN snapshot_tmp.publications p ON LOWER(ow.doi) = LOWER(p.doi);
SQL
fi

# ── Build schema flags for pg_dump ───────────────────────────────────────────
SCHEMA_FLAGS=""
IFS=',' read -ra SCHEMA_LIST <<< "$SCHEMAS"
for schema in "${SCHEMA_LIST[@]}"; do
    schema=$(echo "$schema" | xargs)  # trim whitespace
    SCHEMA_FLAGS="$SCHEMA_FLAGS --schema=$schema"
done

# ── Run pg_dump ───────────────────────────────────────────────────────────────
echo "Exporting schemas: $SCHEMAS ..."

docker exec pubmed_db pg_dump \
    -U "$DB_USER" \
    -d "$DB_NAME" \
    $SCHEMA_FLAGS \
    --no-owner \
    --no-privileges \
    --if-exists \
    --clean \
    > "$SNAPSHOT_FILE"

echo "Export complete: $SNAPSHOT_FILE"
echo "Size: $(du -sh "$SNAPSHOT_FILE" | cut -f1)"

# ── Cleanup temp views ────────────────────────────────────────────────────────
if [[ -n "$DATE_FROM" && -n "$DATE_TO" ]]; then
    docker exec pubmed_db psql -U "$DB_USER" -d "$DB_NAME" \
        -c "DROP SCHEMA IF EXISTS snapshot_tmp CASCADE;"
fi

# ── Log to DSU register ───────────────────────────────────────────────────────
REGISTER_FILE="${OUTPUT_DIR}/dsu_register.csv"
if [[ ! -f "$REGISTER_FILE" ]]; then
    echo "ds_name,schemas,date_from,date_to,snapshot_file,exported_at,expires_at,exported_by" > "$REGISTER_FILE"
fi

EXPIRES=$(date -d '+6 months' '+%Y-%m-%d' 2>/dev/null || date -v +6m '+%Y-%m-%d')
echo "$DS_NAME,$SCHEMAS,${DATE_FROM:-all},${DATE_TO:-all},$SNAPSHOT_FILE,$(date '+%Y-%m-%d'),$EXPIRES,$(whoami)" >> "$REGISTER_FILE"

echo "============================================================"
echo "DONE"
echo "============================================================"
echo "Snapshot : $SNAPSHOT_FILE"
echo "Metadata : $META_FILE"
echo "Register : $REGISTER_FILE"
echo ""
echo "Next steps:"
echo "1. Share $SNAPSHOT_FILE with $DS_NAME securely"
echo "2. Share metadata.txt with schema documentation"
echo "3. Create their DB user and send connection string"
echo "============================================================"
