# Folio

Delivery surfaces are the Racket package, the native browser reader and the GitHub Pages product home. Read the TurLamAI product and design conventions before changing any surface.

- Keep manuscript routing and publication-specific checks in each book. The shared APIs live in `folio/publication.rkt`, reader assets in `folio/assets/` and the reading contract in `design/DESIGN.md`.
- Run new installations with full Racket 9.3 and the checked-in catalog lock. Use `scripts/install`; CI installs browser test tools from `package-lock.json`.
- Verify with `raco test folio/private/passages.rkt folio/tables.rkt folio/publication.rkt folio/links.rkt folio/export.rkt`, build the quickstart twice to fresh directories, compare the outputs, and run `scripts/browser-test` before releasing a revision to consumers.
- Every push to main lets `.github/workflows/sync-pins.yml` open or update one pull request per book with the new pin. It needs the `FOLIO_SYNC_TOKEN` secret on this repository; without it the books keep their pin and the workflow only notes it.
- Build the product home with `scripts/build-site`. Pin site-kit in `site/site-kit.lock`, keep the English and Chinese readmes and site paths in sync, and verify Pages after a deployment.
