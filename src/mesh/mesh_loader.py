"""
MeSH Multilingual Loader

Downloads the official MeSH descriptor XML from NLM and loads:
- Descriptors (30,000+ terms with tree numbers)
- Entry terms / synonyms (English)
- Translations (from partner national libraries)

NLM MeSH download: https://nlm.nih.gov/mesh/download_mesh.html
Annual XML file:   https://nlm.nih.gov/databases/dtd/nlmmedlinecitationset_250101.dtd

Usage:
    python -m src.mesh.mesh_loader --file data/mesh/desc2025.xml
    python -m src.mesh.mesh_loader --download
"""
import argparse
import io
import os
import sys
from pathlib import Path
from lxml import etree
from src.utils.db import get_connection
from src.utils.logger import get_logger

log = get_logger("mesh_loader")


class MeSHLoader:
    """Load MeSH descriptor data into PostgreSQL."""

    def __init__(self):
        self.descriptors = []
        self.synonyms = []
        self.translations = []
        self.stats = {
            "descriptors": 0,
            "synonyms": 0,
            "translations": 0,
            "tree_numbers": 0,
        }

    # ── Parse MeSH XML ──────────────────────────────────────────────

    def parse_mesh_xml(self, filepath: str):
        """
        Parse the NLM MeSH descriptor XML file.

        Expected structure per descriptor:
        <DescriptorRecord>
          <DescriptorUI>D009203</DescriptorUI>
          <DescriptorName><String>Myocardial Infarction</String></DescriptorName>
          <TreeNumberList>
            <TreeNumber>C14.280.647.500</TreeNumber>
          </TreeNumberList>
          <ConceptList>
            <Concept PreferredConceptYN="Y">
              <ScopeNote>Necrosis of the myocardium...</ScopeNote>
              <TermList>
                <Term>
                  <String>Myocardial Infarction</String>
                  <IsPermutedTermYN>N</IsPermutedTermYN>
                </Term>
                <Term>
                  <String>Heart Attack</String>
                  <IsPermutedTermYN>N</IsPermutedTermYN>
                </Term>
              </TermList>
            </Concept>
          </ConceptList>
        </DescriptorRecord>
        """
        log.info(f"Parsing MeSH XML: {filepath}")

        context = etree.iterparse(filepath, events=("end",), tag="DescriptorRecord")

        for event, elem in context:
            try:
                self._parse_descriptor(elem)
            except Exception as e:
                ui = elem.findtext("DescriptorUI")
                log.warning(f"Error parsing descriptor {ui}: {e}")

            # Free memory
            elem.clear()
            while elem.getprevious() is not None:
                del elem.getparent()[0]

        log.info(
            f"Parsed: {self.stats['descriptors']} descriptors, "
            f"{self.stats['synonyms']} synonyms, "
            f"{self.stats['tree_numbers']} tree numbers"
        )

    def _parse_descriptor(self, elem):
        """Parse a single DescriptorRecord element."""
        ui = elem.findtext("DescriptorUI")
        name = elem.findtext("DescriptorName/String")
        if not ui or not name:
            return

        # Tree numbers
        tree_numbers = []
        for tn in elem.findall(".//TreeNumber"):
            if tn.text:
                tree_numbers.append(tn.text.strip())

        # Scope note (definition)
        scope_note = None
        for concept in elem.findall(".//Concept"):
            if concept.get("PreferredConceptYN") == "Y":
                sn = concept.findtext("ScopeNote")
                if sn:
                    scope_note = sn.strip()
                break

        # Year introduced
        year_str = elem.findtext("DateCreated/Year")
        year = int(year_str) if year_str and year_str.isdigit() else None

        # Store descriptor
        self.descriptors.append({
            "descriptor_ui": ui,
            "descriptor_name_en": name,
            "tree_numbers": tree_numbers,
            "scope_note": scope_note,
            "year_introduced": year,
        })
        self.stats["descriptors"] += 1
        self.stats["tree_numbers"] += len(tree_numbers)

        # Entry terms (synonyms) from all concepts
        seen_terms = set()
        for concept in elem.findall(".//Concept"):
            for term in concept.findall(".//Term"):
                term_str = term.findtext("String")
                is_permuted = term.findtext("IsPermutedTermYN") == "Y"

                if term_str and not is_permuted:
                    normalized = term_str.lower().strip()
                    if normalized not in seen_terms:
                        seen_terms.add(normalized)
                        self.synonyms.append({
                            "descriptor_ui": ui,
                            "synonym": term_str.strip(),
                            "synonym_normalized": normalized,
                            "language_code": "en",
                            "synonym_type": "entry_term",
                            "source": "NLM",
                        })
                        self.stats["synonyms"] += 1

        # Also add the preferred name as a synonym for lookup
        name_norm = name.lower().strip()
        if name_norm not in seen_terms:
            self.synonyms.append({
                "descriptor_ui": ui,
                "synonym": name,
                "synonym_normalized": name_norm,
                "language_code": "en",
                "synonym_type": "entry_term",
                "source": "NLM",
            })

    # ── Load custom synonyms from CSV ───────────────────────────────

    def load_custom_synonyms(self, filepath: str):
        """
        Load additional synonyms from a CSV file.

        Expected format (no header):
        descriptor_ui,synonym,language_code,synonym_type
        D009203,heart attack,en,common_name
        D009203,crise cardiaque,fr,common_name
        D009203,Herzinfarkt,de,common_name
        """
        import csv

        log.info(f"Loading custom synonyms from: {filepath}")
        count = 0

        with open(filepath, "r", encoding="utf-8") as f:
            reader = csv.reader(f)
            for row in reader:
                if len(row) < 3:
                    continue
                ui = row[0].strip()
                synonym = row[1].strip()
                lang = row[2].strip()
                syn_type = row[3].strip() if len(row) > 3 else "custom"

                self.synonyms.append({
                    "descriptor_ui": ui,
                    "synonym": synonym,
                    "synonym_normalized": synonym.lower(),
                    "language_code": lang,
                    "synonym_type": syn_type,
                    "source": "custom",
                })
                count += 1

        log.info(f"Loaded {count} custom synonyms")

    # ── Load translations from CSV ──────────────────────────────────

    def load_translations(self, filepath: str):
        """
        Load MeSH translations from a CSV file.

        Expected format (no header):
        descriptor_ui,language_code,language_name,translated_name,source
        D009203,fr,French,Infarctus du myocarde,INSERM
        """
        import csv

        log.info(f"Loading translations from: {filepath}")
        count = 0

        with open(filepath, "r", encoding="utf-8") as f:
            reader = csv.reader(f)
            for row in reader:
                if len(row) < 4:
                    continue

                translated_name = row[3].strip()
                self.translations.append({
                    "descriptor_ui": row[0].strip(),
                    "language_code": row[1].strip(),
                    "language_name": row[2].strip(),
                    "translated_name": translated_name,
                    "translated_norm": translated_name.lower(),
                    "source": row[4].strip() if len(row) > 4 else "unknown",
                })
                count += 1

        log.info(f"Loaded {count} translations")

    # ── Write to PostgreSQL ─────────────────────────────────────────

    def load_to_database(self):
        """Bulk load all parsed data into PostgreSQL."""
        log.info("Loading MeSH data into PostgreSQL...")

        with get_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SET search_path TO pubmed, public")

                # Descriptors
                log.info(f"Loading {len(self.descriptors)} descriptors...")
                for desc in self.descriptors:
                    cur.execute("""
                        INSERT INTO mesh_descriptors
                            (descriptor_ui, descriptor_name_en, tree_numbers, scope_note, year_introduced)
                        VALUES (%s, %s, %s, %s, %s)
                        ON CONFLICT (descriptor_ui) DO UPDATE SET
                            descriptor_name_en = EXCLUDED.descriptor_name_en,
                            tree_numbers = EXCLUDED.tree_numbers,
                            scope_note = EXCLUDED.scope_note,
                            updated_at = NOW()
                    """, (
                        desc["descriptor_ui"],
                        desc["descriptor_name_en"],
                        desc["tree_numbers"],
                        desc["scope_note"],
                        desc["year_introduced"],
                    ))

                # Synonyms (batch using COPY via StringIO)
                log.info(f"Loading {len(self.synonyms)} synonyms...")
                syn_buffer = io.StringIO()
                for s in self.synonyms:
                    syn_buffer.write(
                        f"{s['descriptor_ui']}\t{s['synonym']}\t{s['synonym_normalized']}\t"
                        f"{s['language_code'] or '\\N'}\t{s['synonym_type']}\t{s.get('source', 'NLM')}\n"
                    )
                syn_buffer.seek(0)

                # Clear existing synonyms first
                cur.execute("TRUNCATE mesh_synonyms RESTART IDENTITY")
                cur.copy_from(
                    syn_buffer,
                    "mesh_synonyms",
                    sep="\t",
                    null="\\N",
                    columns=("descriptor_ui", "synonym", "synonym_normalized",
                             "language_code", "synonym_type", "source"),
                )

                # Translations
                if self.translations:
                    log.info(f"Loading {len(self.translations)} translations...")
                    cur.execute("TRUNCATE mesh_translations RESTART IDENTITY")
                    for t in self.translations:
                        cur.execute("""
                            INSERT INTO mesh_translations
                                (descriptor_ui, language_code, language_name,
                                 translated_name, translated_norm, source)
                            VALUES (%s, %s, %s, %s, %s, %s)
                            ON CONFLICT (descriptor_ui, language_code, translated_norm) DO NOTHING
                        """, (
                            t["descriptor_ui"],
                            t["language_code"],
                            t["language_name"],
                            t["translated_name"],
                            t["translated_norm"],
                            t.get("source", "unknown"),
                        ))

                # Update language stats
                cur.execute("""
                    UPDATE mesh_languages l
                    SET total_terms = sub.cnt
                    FROM (
                        SELECT language_code, COUNT(*) AS cnt
                        FROM mesh_synonyms
                        WHERE language_code IS NOT NULL
                        GROUP BY language_code
                    ) sub
                    WHERE l.language_code = sub.language_code
                """)

        log.info("MeSH data loaded successfully!")
        log.info(f"  Descriptors:  {len(self.descriptors):,}")
        log.info(f"  Synonyms:     {len(self.synonyms):,}")
        log.info(f"  Translations: {len(self.translations):,}")


def main():
    parser = argparse.ArgumentParser(description="Load MeSH data into PostgreSQL")
    parser.add_argument(
        "--file", type=str,
        help="Path to NLM MeSH descriptor XML file (e.g., desc2025.xml)"
    )
    parser.add_argument(
        "--synonyms", type=str,
        help="Path to custom synonyms CSV file"
    )
    parser.add_argument(
        "--translations", type=str,
        help="Path to translations CSV file"
    )

    args = parser.parse_args()

    loader = MeSHLoader()

    if args.file:
        loader.parse_mesh_xml(args.file)
    else:
        log.error("Provide --file with the MeSH XML path")
        log.info("Download from: https://nlm.nih.gov/mesh/download_mesh.html")
        sys.exit(1)

    if args.synonyms:
        loader.load_custom_synonyms(args.synonyms)

    if args.translations:
        loader.load_translations(args.translations)

    loader.load_to_database()


if __name__ == "__main__":
    main()
