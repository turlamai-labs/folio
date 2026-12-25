# Whole-book export

The optional exporter assembles chapters in publication order from an already
built Folio directory. It uses the rendered manuscript, including tables and
code, and rewrites chapter links and IDs for the assembled book. Web controls
and feedback boxes are outside the export. Local image files are embedded;
copy remote images into the book before exporting.

The exporter is part of Folio and written in Racket; it needs no Node.js. PDF is
printed by the Chromium-based browser installed on the machine (Chrome, Edge or
Chromium), driven through the `cdp` package that `scripts/install` installs.
Set `CDP_BROWSER` to an executable when no browser is found.

Use the full build of Pandoc 3.8.3 for EPUB. Set `FOLIO_PANDOC` if Pandoc
is outside the shell's executable search path. Use an installed CJK system
font for PDF when the book contains Chinese characters.

From the manuscript checkout, build the site and export:

```sh
raco folio build
raco folio --format pdf --destination book.pdf export
raco folio --format epub --destination book.epub export
```

Use `--output <site-directory>` when the built site is outside `dist/`.
An export fails if the destination already exists. PDF uses A4 pages and a
linked table of contents. EPUB 3 uses reflowable chapter files and a
Pandoc-generated navigation document. Page breaks, fonts and SVG presentation
can vary by installed font or ebook reader. Treat exports as candidates and
review layout, images, links and reading order before distributing them.
