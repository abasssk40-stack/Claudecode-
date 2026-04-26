#!/usr/bin/env python3
"""
extract_pdf_images.py — Extract images from a PDF, labelled by the nearest
section heading above each image.

Usage:
    python3 extract_pdf_images.py <pdf_path> <output_dir>

Outputs:
    <output_dir>/<HEADING_SLUG>_p<page>_i<idx>.png   for each image
    JSON summary to stdout
"""

import sys
import os
import json
import re
import collections
import fitz  # PyMuPDF


def slugify(text: str) -> str:
    text = text.strip().upper()
    text = re.sub(r"[^A-Z0-9]+", "_", text)
    return text.strip("_") or "UNKNOWN"


def detect_heading_font(doc: fitz.Document) -> str:
    """
    Pick the font that appears most frequently in short text spans
    (≤ 60 chars) across all pages — that's almost always the heading font.
    """
    font_counter: collections.Counter = collections.Counter()

    for page in doc:
        blocks = page.get_text("rawdict", flags=fitz.TEXT_PRESERVE_WHITESPACE)["blocks"]
        for block in blocks:
            if block.get("type") != 0:  # 0 = text block
                continue
            for line in block.get("lines", []):
                for span in line.get("spans", []):
                    text = span.get("text", "").strip()
                    font = span.get("font", "")
                    if text and len(text) <= 60 and font:
                        font_counter[font] += 1

    if not font_counter:
        return ""
    return font_counter.most_common(1)[0][0]


def extract_headings_and_images(doc: fitz.Document, heading_font: str, out_dir: str):
    """
    Walk every page. Collect text spans in the heading font as framework labels.
    For each image, find the nearest heading above it on the page (or the last
    heading seen on a prior page).
    """
    os.makedirs(out_dir, exist_ok=True)

    current_heading = "UNKNOWN"
    frameworks_seen: list[str] = []
    images_meta: list[dict] = []

    image_index = 0

    for page_num, page in enumerate(doc, start=1):
        blocks = page.get_text("rawdict", flags=fitz.TEXT_PRESERVE_WHITESPACE)["blocks"]

        # Collect (y0, heading_text) pairs for headings on this page
        page_headings: list[tuple[float, str]] = []
        for block in blocks:
            if block.get("type") != 0:
                continue
            for line in block.get("lines", []):
                for span in line.get("spans", []):
                    font = span.get("font", "")
                    text = span.get("text", "").strip()
                    if font == heading_font and text and len(text) <= 60:
                        y0 = span["origin"][1]
                        page_headings.append((y0, text))

        # Collect images on this page
        image_list = page.get_images(full=True)
        for img_idx, img_ref in enumerate(image_list):
            xref = img_ref[0]

            # Find the image's bounding box on the page
            img_rects = page.get_image_rects(xref)
            img_y = img_rects[0].y0 if img_rects else float("inf")

            # Find the nearest heading above this image on the page
            headings_above = [(y, h) for y, h in page_headings if y <= img_y]
            if headings_above:
                current_heading = max(headings_above, key=lambda t: t[0])[1]
                if current_heading not in frameworks_seen:
                    frameworks_seen.append(current_heading)
            elif not headings_above and page_headings:
                # All headings are below — use current carry-over heading
                pass

            # Extract image bytes
            try:
                base_image = doc.extract_image(xref)
            except Exception:
                continue

            img_bytes = base_image.get("image")
            ext = base_image.get("ext", "png")
            if not img_bytes or len(img_bytes) < 1024:  # skip tiny icons
                continue

            slug = slugify(current_heading)
            filename = f"{slug}_p{page_num:03d}_i{img_idx:02d}.{ext}"
            filepath = os.path.join(out_dir, filename)

            with open(filepath, "wb") as f:
                f.write(img_bytes)

            image_index += 1
            images_meta.append({
                "file": filepath,
                "framework": current_heading,
                "page": page_num,
                "index": img_idx,
            })

    return frameworks_seen, images_meta


def main():
    if len(sys.argv) < 3:
        print("Usage: extract_pdf_images.py <pdf_path> <output_dir>", file=sys.stderr)
        sys.exit(1)

    pdf_path = sys.argv[1]
    out_dir = sys.argv[2]

    if not os.path.isfile(pdf_path):
        print(f"ERROR: PDF not found: {pdf_path}", file=sys.stderr)
        sys.exit(1)

    doc = fitz.open(pdf_path)
    heading_font = detect_heading_font(doc)
    frameworks, images = extract_headings_and_images(doc, heading_font, out_dir)
    doc.close()

    # Build framework → count map
    framework_counts: dict[str, int] = {}
    for img in images:
        fw = img["framework"]
        framework_counts[fw] = framework_counts.get(fw, 0) + 1

    result = {
        "heading_font": heading_font,
        "frameworks": frameworks,
        "framework_counts": framework_counts,
        "total_images_extracted": len(images),
        "images": images,
    }

    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
