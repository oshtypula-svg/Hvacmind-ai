# Knowledge base

The knowledge base is HVACMind's core asset: authorized manufacturer documentation, normalized equipment models, and verified fault codes, all with provenance. The model reasons over it; it is never the source of truth for specifications.

## Scope

Categories (eventual): heating (furnaces, boilers, hydronics, ignition, combustion, gas valves, pressure switches, flame sensing, inducers, venting), air conditioning (condensers, coils, compressors, capacitors, contactors, refrigerant circuits, TXV/EEV), heat pumps (conventional, inverter, dual fuel, defrost, reversing valves), commercial (RTUs, VRF/VRV, chillers, towers, VAV, MUA, economizers, BAS), refrigeration (walk-ins, controls, defrost, refrigerant properties), electrical and controls (transformers, relays, boards, ECM/PSC, VFDs, thermostats, zoning, communicating systems), air distribution (static, airflow, blowers, ventilation, ERV/HRV, IAQ).

Manufacturers (target list): Lennox, Carrier, Bryant, Goodman, Amana, Trane, American Standard, Rheem, Ruud, York, Bosch, Daikin, Mitsubishi Electric, LG, Fujitsu, AAON, Laars, Navien, Lochinvar, Weil-McLain, Aprilaire, Honeywell, Resideo, Ecobee, Nest, Copeland, Emerson.

**Start small**: a handful of verified Lennox and Carrier documents, with documented permission, until ingestion and retrieval pass evals. Expand only after that.

## Licensing rules

- Public availability ≠ permission to copy, store, index, or redistribute.
- Every document has `license_status` (`unknown` by default) and per-use grants in `document_permissions` (`internal_retrieval`, `quote_excerpts`, `display_full`, `redistribute`) with the basis (agreement, written permission, license terms URL), who recorded it, and optional expiry.
- Retrieval SQL refuses anything not `permitted` with an active `internal_retrieval` grant. Quoting excerpts to users additionally requires `quote_excerpts`.
- Never bypass logins, paywalls, robots rules, rate limits, or other access controls. No bulk scraping without owner approval and a permission record.
- Administrators can remove a document; chunks and embeddings are deleted with it.

## Ingestion pipeline (Phase 3)

1. **Receive** an authorized file or approved URL (admin only). Record source and permission first.
2. **Validate**: PDF magic bytes, size limit, page count, not encrypted; malware scanning before any parsing beyond PDF text extraction.
3. **Hash** (SHA-256) → reject duplicates (`document_versions.sha256` unique); same title + new hash = new version.
4. **Extract** text per page (page numbers preserved), plus metadata (title, revision, publication date). Scanned PDFs: OCR with page mapping; flag low-confidence pages.
5. **Classify**: manufacturer (aliases, parent brands), document type, applicable models (regex candidates + normalization + admin confirmation).
6. **Chunk** by headings/sections (≈300–800 tokens, small overlap), never crossing document boundaries; keep `page_start/page_end`, `section_title`.
7. **Index**: tsvector (generated), model numbers found in the chunk (normalized), embeddings when configured (`embedding_model` recorded).
8. **Activate**: set `current_version_id`, mark previous version `superseded`, status `active`.
9. **Fault codes**: extracted candidates stored only with `source_chunk_id`; `verified=false` until an admin confirms against the page.

## Library tool (implemented in Phase 3)

Runs on an administrator's machine with the Supabase secret key in the environment (never as an argument):

```bash
cd backend
export SUPABASE_URL=https://<ref>.supabase.co SUPABASE_SECRET_KEY=...   # from the Supabase dashboard; never commit
npm run library -- inspect manual.pdf                       # offline: pages, chunks, model candidates, scanned-page warning
npm run library -- add-manufacturer --name "Lennox" --slug lennox
npm run library -- add manual.pdf --title "..." --type service_manual --manufacturer lennox --revision "..." --source-url "..."
npm run library -- grant <document-id> --permission internal_retrieval --basis "Written permission from <who>, <date>, ref <id>"
npm run library -- grant <document-id> --permission quote_excerpts --basis "..."   # optional: allows short quotes
npm run library -- remove <document-id> --reason "..."
```

`add` with `--document-id` stores a new revision; the previous one becomes `superseded` and is no longer retrieved. Every ingest and removal is written to `audit_logs`.

Not yet implemented: OCR for scanned PDFs, embeddings (needs an approved embedding provider), automatic fault-code extraction.

## Retrieval (RAG)

1. Extract equipment info from the question + conversation + linked equipment (manufacturer, model, fault codes).
2. Decide if retrieval is needed (Research mode, model numbers, fault codes, "spec/manual/wiring" terms, diagnostic mode).
3. Call `search_document_chunks` with filters (manufacturer, doc types, model numbers).
4. Rank with reciprocal-rank fusion (full-text + vector + exact model match); cap to ≤ 8 chunks and a 12,000-character budget. Full-text terms are ORed so the best partial match ranks first.
5. Pass excerpts as untrusted data with ordinal labels.
6. Generate; validate that every `[n]` maps to a passed excerpt; emit citation events and persist `citations` rows for valid ones only; strip invalid markers from the saved reply; add a notice to uncited Research answers.
7. Communicate missing or conflicting evidence (e.g. two revisions disagree → show both with revisions).

## Embedding model changes

`document_chunks.embedding` is `vector(1536)`. To switch models: add a new column with the new dimension, backfill in batches, build its HNSW index, switch the search function, then drop the old column. `embedding_model` identifies what produced each vector.

## Equipment data

- `equipment_models.verified` can only be true with a `source_document_id`.
- Serial-number date decoding is a documented, per-manufacturer rule set to be added only from authorized sources; until then the app says decoding is unavailable.

## Contributed repair cases

User-reported fixes are stored only with explicit consent, are anonymized, go to a reviewer queue, and never become verified knowledge automatically. Approved cases are presented as "field reports" distinct from manufacturer documentation.
