# static-remix

Turns a PDF of winning competitor static ads into on-brand recreations for your product, using Gemini 3 Pro Image Preview (Nano Banana Pro) for image generation.

---

## How to invoke

```
/static-remix [path/to/winning-statics.pdf]
```

If no path is given, ask the user: "What is the path to your competitor ad PDF?"

---

## Execution pipeline — follow every step in order

### STEP 1 — Resolve PDF and create run folder

1. Resolve the PDF path (expand `~`, handle relative paths). Confirm the file exists; if not, tell the user and stop.
2. Create the dated run folder:
   ```
   RUN_DIR=~/.claude/skills/static-remix/runs/$(date +%Y%m%d-%H%M)
   mkdir -p "$RUN_DIR/frames" "$RUN_DIR/production"
   ```
3. Print: `Run folder: $RUN_DIR`

---

### STEP 2 — Extract images from PDF, labelled by framework heading

Run the extractor script. It uses PyMuPDF to:
- Auto-detect the heading font (most-used font in short spans across pages)
- Track the nearest heading above each image
- Save each image as `frames/<HEADING_SLUG>_<page>_<idx>.png`

```bash
python3 ~/.claude/skills/static-remix/scripts/extract_pdf_images.py \
    "$PDF_PATH" "$RUN_DIR/frames"
```

The script prints a JSON summary like:
```json
{"heading_font": "Helvetica-Bold", "frameworks": ["US VS THEM", "BOLD CLAIM", ...], "images": [...]}
```

Parse that JSON and keep the `frameworks` list and `images` list for later steps.

---

### STEP 3 — Ask the user four required questions (never skip, never default)

Load the `AskUserQuestion` tool. Ask all four questions **in a single call** with a clear numbered list. Never silently assume answers.

Present it like this:

```
I extracted the following ad frameworks from your PDF:
  [list each detected framework and how many example images it has]

Please answer all four questions:

1. Product URL (required — no default)
2. Total images you want (e.g. 10, 50, 100)
3. Variations per concept (usually 2 — same framework, one axis changes per variation, e.g. camera angle or overlay wording)
4. How many of each framework to produce — assign a count to each framework I listed above.
   You can say "even split" to distribute evenly.
   Rule: (per-framework counts × variations per concept) must sum to your total from Q2.
```

After getting the answers:
- If the user says "even split", calculate counts: `count_per_framework = total_images / variations / num_frameworks` (round to int, distribute remainder to first framework).
- Validate: `sum(framework_counts) × variations == total_images`. If not, show the mismatch clearly and use `AskUserQuestion` again to ask the user to fix it. Repeat until it balances.
- Compute: `total_concepts = total_images / variations`
- Compute estimated cost: `estimated_cost = total_images × 0.25`
- If `estimated_cost > 10`, ask for explicit confirmation before proceeding:
  ```
  Estimated cost: $<X> (<total_images> images × $0.25 each). Proceed? (yes/no)
  ```

---

### STEP 4 — Fetch product page and product photo

1. Use the `WebFetch` tool to fetch the product URL the user gave.
2. Extract the product photo URL:
   - For Shopify stores, also fetch `<product_url>.json` to get `product.images[0].src` (the full-res image URL).
   - Otherwise, look for the largest `<img>` with a product-looking `src` in the page HTML.
3. Download the product photo using Bash:
   ```bash
   curl -sL "<image_url>" -o "$RUN_DIR/product_photo.jpg"
   ```
4. Open the downloaded photo with the **Read tool** (not just text on the page). Write a concrete visual description covering:
   - Bottle/package shape and primary color
   - Cap or closure color
   - Label typography style and colors
   - Product contents color (capsule/softgel/liquid/powder)
   - Brand palette (2–4 hex-ish colors)
   - Any distinctive graphic elements

   Save this description to `$RUN_DIR/brand_visual.txt`.

   > CRITICAL: You MUST view the image with the Read tool. Do not describe the product from page text alone. The visual description drives brand consistency across all generated images.

---

### STEP 5 — Analyse source examples

For each framework the user wants to produce, pick up to 3 example images from `$RUN_DIR/frames/` with that framework's label. Open each with the **Read tool** and write a teardown:

```
Framework: <NAME>
File: <path>
Teardown:
  - What it does: <1 sentence>
  - Psychological mechanism: <1 sentence>
  - Keep: <elements to preserve>
  - Swap: <what to replace with my brand>
```

Save all teardowns to `$RUN_DIR/teardowns.txt`.

---

### STEP 6 — Write production briefs (one per concept)

For each concept (total_concepts in total), write a brief in `$RUN_DIR/briefs.txt`:

```
CONCEPT <NN> — <FRAMEWORK>
Scene: <detailed visual description of the shot>
Headline: "<exact copy — pull price/offer verbatim from the product page; never invent numbers>"
Caption: "<copy>"
Text overlays: "<quoted text and placement>"
Reference photo: $RUN_DIR/product_photo.jpg
Variation axis: <single thing that differs between var_01 and var_02, e.g. "camera angle: overhead vs 45-degree" or "overlay wording: 'Try risk-free' vs 'Limited offer'">

VAR_01 prompt: <full generation prompt for variation 1>
VAR_02 prompt: <full generation prompt for variation 2>
```

Rules for briefs:
- Every brief must reference the brand visual description from `brand_visual.txt`.
- Pricing, offer copy, and quantities must come verbatim from the product page — never invented.
- Each variation changes exactly ONE axis.

---

### STEP 7 — Generate images with Nano Banana Pro (Gemini 3 Pro Image Preview)

Ensure the Gemini bash helper exists and is executable:
```bash
chmod +x ~/.claude/skills/static-remix/scripts/gemini-image-ref.sh
```

Check `$GEMINI_API_KEY` is set:
```bash
[ -n "$GEMINI_API_KEY" ] || { echo "ERROR: GEMINI_API_KEY not set. Export it and re-run."; exit 1; }
```

For each concept NN (01…total_concepts) and each variation MM (01…variations):

```bash
~/.claude/skills/static-remix/scripts/gemini-image-ref.sh \
    "<VAR_MM prompt from brief>" \
    "1:1" \
    "$RUN_DIR/production/concept_$(printf '%02d' $NN)_var_$(printf '%02d' $MM).png" \
    "$RUN_DIR/product_photo.jpg"
```

- Always pass `$RUN_DIR/product_photo.jpg` as the reference image on every call.
- Run sequentially (not in parallel) to avoid rate limits.
- If a call returns an HTTP 500, record it and retry it at the end (up to 2 retries).
- Print progress: `Generating concept_NN_var_MM.png (X of Y)...`
- Track which succeeded and which failed.

---

### STEP 8 — Write report.txt

Write `$RUN_DIR/report.txt`:

```
STATIC-REMIX RUN REPORT
========================
Run folder : <RUN_DIR>
PDF        : <PDF_PATH>
Product URL: <URL>
Date       : <YYYYMMDD-HHMM>

IMAGES PRODUCED
---------------
Total requested : <N>
Successfully generated: <N>
Failed (need retry)   : <list or "none">

TOP 3 CONCEPTS TO TEST FIRST
------------------------------
1. Concept <NN> (<framework>) — <one-line reason it has highest potential>
2. Concept <NN> (<framework>) — <one-line reason>
3. Concept <NN> (<framework>) — <one-line reason>

TESTING PLAYBOOK
-----------------
Budget per creative : $50–$100 ad spend per concept before judging
Kill criteria       : CTR < 0.8% after $50 spend, or CPC > 3× target
Winner criteria     : CTR > 2% and CPC within target at $100 spend
Recommended cadence : Launch top 3 first; bring in next 3 after 72 h of data

PER-CONCEPT DETAILS
--------------------
[For each concept:]
Concept <NN> — <FRAMEWORK>
  Headline  : "<copy>"
  Caption   : "<copy>"
  Var 01    : <variation axis value>
  Var 02    : <variation axis value>
  Files     : concept_NN_var_01.png, concept_NN_var_02.png
```

---

### STEP 9 — Final chat summary

Reply to the user with ONLY this (do not dump the full report):

```
Done! Here's your run summary:

Run folder : <RUN_DIR>
Images     : <X> generated (of <Y> requested)

Top 3 to test first:
  1. Concept <NN> (<framework>) — <one-liner>
  2. Concept <NN> (<framework>) — <one-liner>
  3. Concept <NN> (<framework>) — <one-liner>

Full report: <RUN_DIR>/report.txt
Production images: <RUN_DIR>/production/
```
