"""
PMC Full-Text XML Parser

PMC articles follow the JATS (Journal Article Tag Suite) XML format.
This parser extracts structured sections from the full text:
  - Introduction
  - Methods / Materials and Methods
  - Results
  - Discussion
  - Conclusion

It also extracts counts for figures, tables, references, and supplements.
"""
from typing import Dict, Optional, Any
from lxml import etree
from src.utils.logger import get_logger

log = get_logger("pmc_parser")

# Common section title patterns → normalized section names
SECTION_MAP = {
    # Introduction
    "introduction": "intro",
    "background": "intro",
    "context": "intro",
    "overview": "intro",
    "rationale": "intro",
    
    # Methods
    "methods": "methods",
    "method": "methods",
    "materials and methods": "methods",
    "materials & methods": "methods",
    "methodology": "methods",
    "study design": "methods",
    "experimental": "methods",
    "procedures": "methods",
    "patients and methods": "methods",
    "subjects and methods": "methods",
    "data and methods": "methods",
    "data collection": "methods",
    
    # Results
    "results": "results",
    "findings": "results",
    "outcomes": "results",
    "observations": "results",
    
    # Discussion
    "discussion": "discussion",
    "interpretation": "discussion",
    "analysis": "discussion",
    
    # Conclusion
    "conclusion": "conclusion",
    "conclusions": "conclusion",
    "summary": "conclusion",
    "concluding remarks": "conclusion",
    "implications": "conclusion",
}


def _extract_text(element) -> str:
    """
    Extract all text from an XML element and its children.
    Handles nested elements like <italic>, <bold>, <xref>, etc.
    """
    if element is None:
        return ""
    return etree.tostring(element, method="text", encoding="unicode").strip()


def _classify_section(title: str) -> Optional[str]:
    """Map a section title to a normalized section name."""
    if not title:
        return None
    normalized = title.lower().strip().rstrip(".:;")
    
    # Exact match first
    if normalized in SECTION_MAP:
        return SECTION_MAP[normalized]
    
    # Partial match — check if any key is contained in the title
    for key, section in SECTION_MAP.items():
        if key in normalized:
            return section
    
    return None


def parse_pmc_article(xml_text: str) -> Optional[Dict[str, Any]]:
    """
    Parse a PMC full-text XML article into structured data.

    Args:
        xml_text: Raw XML string of a single PMC article

    Returns:
        Dict with keys:
            pmc_id, pmid, full_text, sections, figures_count,
            tables_count, references_count, supplementary_count
    """
    try:
        root = etree.fromstring(xml_text.encode("utf-8"))
    except etree.XMLSyntaxError as e:
        log.warning(f"XML parse error: {e}")
        return None

    # Handle both <article> as root and nested <article>
    article = root if root.tag == "article" else root.find(".//article")
    if article is None:
        log.warning("No <article> element found")
        return None

    # ── Extract IDs ─────────────────────────────────────────────────
    pmc_id = None
    pmid = None
    for aid in article.findall(".//article-id"):
        id_type = aid.get("pub-id-type", "")
        if id_type == "pmc" and aid.text:
            pmc_id = f"PMC{aid.text.strip()}"
        elif id_type == "pmid" and aid.text:
            try:
                pmid = int(aid.text.strip())
            except ValueError:
                pass

    if not pmc_id:
        log.warning("No PMC ID found in article")
        return None

    # ── Extract body text ───────────────────────────────────────────
    body = article.find(".//body")
    full_text_parts = []
    sections = {
        "intro": [],
        "methods": [],
        "results": [],
        "discussion": [],
        "conclusion": [],
    }

    if body is not None:
        for sec in body.findall(".//sec"):
            # Get section title
            title_el = sec.find("title")
            section_title = _extract_text(title_el) if title_el is not None else ""
            
            # Get section text (all paragraphs)
            sec_text_parts = []
            for p in sec.findall(".//p"):
                p_text = _extract_text(p)
                if p_text:
                    sec_text_parts.append(p_text)
            
            sec_text = "\n".join(sec_text_parts)
            
            if sec_text:
                # Add to full text
                if section_title:
                    full_text_parts.append(f"\n{section_title}\n{sec_text}")
                else:
                    full_text_parts.append(sec_text)
                
                # Classify into structured sections
                section_name = _classify_section(section_title)
                if section_name and section_name in sections:
                    sections[section_name].append(sec_text)

        # If no sections found, get all paragraphs directly
        if not full_text_parts:
            for p in body.findall(".//p"):
                p_text = _extract_text(p)
                if p_text:
                    full_text_parts.append(p_text)

    # Also grab abstract if present (for completeness)
    abstract_parts = []
    for abs_el in article.findall(".//abstract"):
        for p in abs_el.findall(".//p"):
            p_text = _extract_text(p)
            if p_text:
                abstract_parts.append(p_text)
        # Also handle AbstractText elements
        abs_text = _extract_text(abs_el)
        if abs_text and abs_text not in abstract_parts:
            abstract_parts.append(abs_text)

    # Build full text: abstract + body
    full_text = ""
    if abstract_parts:
        full_text += "ABSTRACT\n" + "\n".join(abstract_parts) + "\n\n"
    full_text += "\n".join(full_text_parts)

    # ── Count elements ──────────────────────────────────────────────
    figures_count = len(article.findall(".//fig"))
    tables_count = len(article.findall(".//table-wrap"))
    references_count = len(article.findall(".//ref"))
    supplementary_count = len(article.findall(".//supplementary-material"))

    # ── Build result ────────────────────────────────────────────────
    result = {
        "pmc_id": pmc_id,
        "pmid": pmid,
        "full_text": full_text.strip() if full_text.strip() else None,
        "section_intro": "\n".join(sections["intro"]) or None,
        "section_methods": "\n".join(sections["methods"]) or None,
        "section_results": "\n".join(sections["results"]) or None,
        "section_discussion": "\n".join(sections["discussion"]) or None,
        "section_conclusion": "\n".join(sections["conclusion"]) or None,
        "figures_count": figures_count,
        "tables_count": tables_count,
        "references_count": references_count,
        "supplementary_count": supplementary_count,
        "word_count": len(full_text.split()) if full_text else 0,
    }

    log.debug(
        f"Parsed {pmc_id}: {result['word_count']} words, "
        f"{figures_count} figures, {tables_count} tables"
    )

    return result
