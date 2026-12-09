# Live kit

## Safety rules

`tests/e2e/live/README.md` holds the bootstrap, fixtures, helpers and known traps. Its safety rules bind:

- The guard (`requireThrowawayCatalog()` in `lib/catalog-guard.mjs`) refuses catalogs under `~/Pictures/Lightroom`, then accepts a catalog whose folder holds `lragent-live-catalog.json` or that `LRAGENT_LIVE_THROWAWAY_CATALOG` names. It cannot recognise a personal catalog stored elsewhere: check the catalog before opting it in.
- One-shot `mcp-runner.mjs tool` calls and `node server/dist/index.js call` are not guarded.
- `mise run live:setup` switches Lightroom away from the open catalog to a new one.
- Never commit a `.lrcat` or a photo whose licence does not allow redistribution. Bundled fixtures carry their source, licence and hash in `tests/e2e/live/fixtures/SOURCES.md`.
- Back up the installed bundle outside `$TMPDIR` before installing a candidate (`install-bundle.mjs` does it) and restore it afterwards.
- A listening socket does not prove requests work: confirm with a tool call. Never force quit Lightroom or remove another process's socket.
- Make temporary collections and keywords uniquely named, delete only those, and confirm the catalog's original state afterwards.
