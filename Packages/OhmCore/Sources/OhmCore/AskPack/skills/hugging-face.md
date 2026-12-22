Read model/dataset cards, exact license filters, and dataset-server rows via JSON.

# Skill: Hugging Face (`huggingface.co`)
- Repos: `/<org>/<model>`, `/datasets/<org>/<name>`, `/spaces/<org>/<name>`; files at `/tree/main`, raw at `/raw/main/<path>`.
- Metadata JSON: `/api/models/<org>/<model>` (or `/api/datasets/...`) for tags, downloads, license, and files.
- Search with exact filter syntax: `/models?search=<terms>&license=license:apache-2.0&sort=downloads` (use `license=license:<id>`, not `license=<id>` which is silently ignored).
- JS dataset viewer rows: `https://datasets-server.huggingface.co/first-rows?dataset=<id>&config=default&split=train`.
- Report license and gating; never accept gated terms, create tokens, or like without explicit user intent.
