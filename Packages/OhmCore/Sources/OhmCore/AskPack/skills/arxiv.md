Read abstracts, HTML full text, and run exact date-range or journal_ref searches.

# Skill: arXiv (`arxiv.org`)
- Normalize links to `/abs/<id>` and `browser_read`: title, authors, abstract, versions (`v1`, `v2`). Prefer `/html/<id>` over `/pdf/<id>` for full text.
- New papers: `/list/<category>/new` (`cs.LG`); basic search: `/search/?query=<terms>&searchtype=all` (or `searchtype=journal_ref` for journal refs).
- Advanced search: `/search/advanced?terms-0-operator=AND&terms-0-term=<q>&terms-0-field=journal_ref&date-filter_by=date_range&date-from_date=2023-10-01&date-to_date=2023-11-01&date-date_type=announced_date_first`.
- Announced `date-to_date` is exclusive: for all of Oct 2023 use `2023-10-01` to `2023-11-01` (not `10-31`, which returns 0 results).
- Cite `arXiv:<id>` with version; flag preprints as not peer reviewed.
