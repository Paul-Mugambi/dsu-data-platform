"""
Stream XML parser for PubMed/MEDLINE records.
Uses lxml.iterparse for memory-efficient processing.
"""
from pathlib import Path
from typing import Generator, Dict, List, Any, Optional
from lxml import etree
from src.utils.logger import get_logger

log = get_logger("xml_parser")


def _text(element, path: str, default: str = None) -> Optional[str]:
    """Safely extract text from an XML element."""
    el = element.find(path)
    return el.text.strip() if el is not None and el.text else default


def _attr(element, path: str, attr: str, default: str = None) -> Optional[str]:
    """Safely extract attribute from an XML element."""
    el = element.find(path)
    return el.get(attr, default) if el is not None else default


def _parse_date(element) -> dict:
    """Parse a PubMed date element into components."""
    if element is None:
        return {"year": None, "month": None, "day": None, "date_str": None}

    year = _text(element, "Year")
    month = _text(element, "Month")
    day = _text(element, "Day")

    # Convert month name to number if needed
    month_map = {
        "Jan": 1, "Feb": 2, "Mar": 3, "Apr": 4, "May": 5, "Jun": 6,
        "Jul": 7, "Aug": 8, "Sep": 9, "Oct": 10, "Nov": 11, "Dec": 12,
    }
    month_num = None
    if month:
        month_num = month_map.get(month, None)
        if month_num is None:
            try:
                month_num = int(month)
            except ValueError:
                month_num = None

    day_num = int(day) if day and day.isdigit() else None
    year_num = int(year) if year and year.isdigit() else None

    # Build ISO date string
    date_str = None
    if year_num:
        date_str = f"{year_num:04d}"
        if month_num:
            date_str += f"-{month_num:02d}"
            if day_num:
                date_str += f"-{day_num:02d}"
            else:
                date_str += "-01"
        else:
            date_str += "-01-01"

    return {
        "year": year_num,
        "month": month_num,
        "day": day_num,
        "date_str": date_str,
    }


def parse_article(article_elem) -> Dict[str, Any]:
    """
    Parse a single PubmedArticle XML element into a structured dict.

    Returns:
        dict with keys: publication, authors, mesh_terms, keywords,
                       publication_types, grants, references
    """
    medline = article_elem.find(".//MedlineCitation")
    if medline is None:
        return None

    pmid_el = medline.find("PMID")
    if pmid_el is None or not pmid_el.text:
        return None

    pmid = int(pmid_el.text)
    article = medline.find("Article")

    # ── Publication ─────────────────────────────────────────────────
    pub_date = _parse_date(
        article.find(".//PubDate") if article is not None else None
    )

    journal = article.find("Journal") if article is not None else None

    publication = {
        "pmid": pmid,
        "title": _text(article, "ArticleTitle") if article is not None else None,
        "abstract": None,
        "doi": None,
        "pmc_id": None,
        "journal_title": _text(journal, "Title") if journal is not None else None,
        "journal_iso": _text(journal, "ISOAbbreviation") if journal is not None else None,
        "journal_issn": _text(journal, "ISSN") if journal is not None else None,
        "volume": _text(journal, "JournalIssue/Volume") if journal is not None else None,
        "issue": _text(journal, "JournalIssue/Issue") if journal is not None else None,
        "pages": _text(article, "Pagination/MedlinePgn") if article is not None else None,
        "pub_date": pub_date["date_str"],
        "pub_year": pub_date["year"] or 1900,
        "pub_month": pub_date["month"],
        "pub_day": pub_date["day"],
        "language": _text(article, "Language") if article is not None else None,
        "country": _text(medline, "MedlineJournalInfo/Country"),
        "medline_status": medline.get("Status"),
        "date_created": None,
        "date_completed": None,
        "date_revised": None,
    }

    # Abstract (concatenate all parts)
    if article is not None:
        abstract_parts = []
        for abs_text in article.findall(".//AbstractText"):
            label = abs_text.get("Label", "")
            text = abs_text.text or ""
            # Include tail text (text after child elements)
            full_text = etree.tostring(abs_text, method="text", encoding="unicode").strip()
            if label:
                abstract_parts.append(f"{label}: {full_text}")
            else:
                abstract_parts.append(full_text)
        publication["abstract"] = "\n".join(abstract_parts) if abstract_parts else None

    # DOI and PMC ID from ArticleIdList
    pubmed_data = article_elem.find("PubmedData")
    if pubmed_data is not None:
        for aid in pubmed_data.findall(".//ArticleId"):
            id_type = aid.get("IdType", "")
            if id_type == "doi" and aid.text:
                publication["doi"] = aid.text.strip()
            elif id_type == "pmc" and aid.text:
                publication["pmc_id"] = aid.text.strip()

    # Dates
    for date_type, field in [
        ("DateCreated", "date_created"),
        ("DateCompleted", "date_completed"),
        ("DateRevised", "date_revised"),
    ]:
        d = _parse_date(medline.find(date_type))
        publication[field] = d["date_str"]

    # ── Authors ─────────────────────────────────────────────────────
    authors = []
    author_list = article.find("AuthorList") if article is not None else None
    if author_list is not None:
        for i, auth in enumerate(author_list.findall("Author"), 1):
            collective = _text(auth, "CollectiveName")
            affiliations = []
            for aff in auth.findall(".//AffiliationInfo/Affiliation"):
                if aff.text:
                    affiliations.append(aff.text.strip())

            # Try to get ORCID from Identifier
            orcid = None
            for ident in auth.findall("Identifier"):
                if ident.get("Source") == "ORCID" and ident.text:
                    orcid = ident.text.strip()

            authors.append({
                "pmid": pmid,
                "last_name": _text(auth, "LastName"),
                "fore_name": _text(auth, "ForeName"),
                "initials": _text(auth, "Initials"),
                "orcid": orcid,
                "author_order": i,
                "is_collective": collective is not None,
                "collective_name": collective,
                "affiliations": "; ".join(affiliations) if affiliations else None,
            })

    # ── MeSH Terms ──────────────────────────────────────────────────
    mesh_terms = []
    for heading in medline.findall(".//MeshHeading"):
        descriptor = heading.find("DescriptorName")
        if descriptor is not None:
            # Descriptor without qualifier
            qualifiers = heading.findall("QualifierName")
            if not qualifiers:
                mesh_terms.append({
                    "pmid": pmid,
                    "descriptor_ui": descriptor.get("UI"),
                    "descriptor_name": descriptor.text,
                    "qualifier_ui": None,
                    "qualifier_name": None,
                    "is_major_topic": descriptor.get("MajorTopicYN") == "Y",
                })
            else:
                for qual in qualifiers:
                    mesh_terms.append({
                        "pmid": pmid,
                        "descriptor_ui": descriptor.get("UI"),
                        "descriptor_name": descriptor.text,
                        "qualifier_ui": qual.get("UI"),
                        "qualifier_name": qual.text,
                        "is_major_topic": qual.get("MajorTopicYN") == "Y",
                    })

    # ── Keywords ────────────────────────────────────────────────────
    keywords = []
    for kw in medline.findall(".//Keyword"):
        if kw.text:
            keywords.append({
                "pmid": pmid,
                "keyword": kw.text.strip(),
                "is_major_topic": kw.get("MajorTopicYN") == "Y",
            })

    # ── Publication Types ───────────────────────────────────────────
    pub_types = []
    if article is not None:
        for pt in article.findall(".//PublicationType"):
            if pt.text:
                pub_types.append({
                    "pmid": pmid,
                    "type_ui": pt.get("UI"),
                    "type_name": pt.text.strip(),
                })

    # ── Grants ──────────────────────────────────────────────────────
    grants = []
    if article is not None:
        for grant in article.findall(".//Grant"):
            grants.append({
                "pmid": pmid,
                "grant_id": _text(grant, "GrantID"),
                "acronym": _text(grant, "Acronym"),
                "agency": _text(grant, "Agency"),
                "country": _text(grant, "Country"),
            })

    # ── References ──────────────────────────────────────────────────
    references = []
    if pubmed_data is not None:
        for ref in pubmed_data.findall(".//ReferenceList/Reference"):
            for aid in ref.findall(".//ArticleId"):
                if aid.get("IdType") == "pubmed" and aid.text:
                    try:
                        references.append({
                            "pmid": pmid,
                            "cited_pmid": int(aid.text),
                        })
                    except ValueError:
                        pass

    return {
        "publication": publication,
        "authors": authors,
        "mesh_terms": mesh_terms,
        "keywords": keywords,
        "publication_types": pub_types,
        "grants": grants,
        "references": references,
    }


def parse_xml_file(filepath: Path) -> Generator[Dict[str, Any], None, None]:
    """
    Stream-parse a PubMed XML file, yielding one parsed article at a time.
    Memory-efficient: processes one <PubmedArticle> element at a time.
    """
    log.info(f"Parsing: {filepath.name}")
    count = 0
    errors = 0

    context = etree.iterparse(str(filepath), events=("end",), tag="PubmedArticle")

    for event, elem in context:
        try:
            result = parse_article(elem)
            if result:
                count += 1
                yield result
        except Exception as e:
            errors += 1
            pmid = _text(elem, ".//PMID")
            log.warning(f"Error parsing PMID {pmid}: {e}")

        # Free memory
        elem.clear()
        while elem.getprevious() is not None:
            del elem.getparent()[0]

    log.info(f"Parsed {filepath.name}: {count} articles, {errors} errors")
