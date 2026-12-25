# Folio

**English** · [简体中文](README.zh-CN.md)

Folio builds technical manuscripts into static books. Racket and Pollen render
the chapters, and a dependency-free HTML, CSS and JavaScript reader provides
navigation, passage search, reading preferences and copyable examples.

## Try it

Install the full distribution of Racket **9.3** and ensure `racket` and `raco`
are available on your path. From a checkout of this repository:

```sh
scripts/install
raco folio --manifest examples/quickstart/folio.rktd build
raco folio --manifest examples/quickstart/folio.rktd check
python3 -m http.server 8765 --directory dist
```

On Windows run `racket scripts/install.rkt` instead of `scripts/install`.
Visit `http://127.0.0.1:8765/`. The quickstart is a two-chapter Chinese sample.
The installer uses this repository's catalog snapshot and checks the installed
commits. If your existing Racket environment has conflicting packages, set
`PLTUSERHOME` to a fresh absolute directory for both installation and use.
Build into a fresh output path with `--output`. A failed build leaves no partial
publication at that path.

## Publish a book

Use [the quickstart manifest](examples/quickstart/folio.rktd) and
[its stage module](examples/quickstart/stage.rkt) as a starting point.
The manifest's `stage` module writes Pollen sources into `(publication-root)`
and calls `write-chapter-index` with book metadata and entries. The build
renders the files, assigns stable passage IDs for a given manuscript, verifies
the output, and emits a static directory for any static host. A manifest may
copy public files and supply a book-specific verifier. Folio also renders the
grouped homepage directory (`directory`), the pages for moved routes
(`redirects`) and the former heading anchors (`anchors`) of a book, and keeps
all three in check. Route shape and content-specific rules stay in the book
repository. Existing flat directories remain supported.

`raco folio --destination links.json --site https://example.org/ links` writes
the external link inventory of a built publication (the site defaults to the
publication CNAME), with one advisory network result per link for each host
named with `--check-host`.

Pin Folio by the full Git commit in CI. The included
[`build-book` action](.github/actions/build-book/action.yml) builds twice,
compares both output trees and exercises the reader in Chromium. Each push to
`main` opens or updates one pull request per book in the organization with the
new pin; that workflow needs the `FOLIO_SYNC_TOKEN` secret. For API and
manifest details see [Architecture](design/ARCHITECTURE.md).

## Reader and accessibility

The [design contract](design/DESIGN.md) covers desktop, tablet and phone layouts.
Use Ctrl/⌘+K or slash to open search. Preferences and reading position are
stored in the browser for each book. Chapter routes, the homepage directory and
passage URLs remain readable with JavaScript disabled. The reader interface is
currently Chinese.

## Status and feedback

Folio is listed in the [Racket Package Catalog](https://pkgs.racket-lang.org/package/folio). Use a pinned Git checkout and the lockfile for reproducible builds.
The reader includes a print stylesheet for individual chapters.
[Whole-book PDF and EPUB export](design/EXPORT.md) is available as a preview. Report issues and proposed changes
through this repository's Issues. Folio is available under the [MIT License](LICENSE).
