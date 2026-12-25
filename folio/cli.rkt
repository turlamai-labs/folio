#lang racket/base
(require racket/cmdline racket/runtime-path racket/system "publication.rkt" "links.rkt")
(define manifest "folio.rktd")
(define output "dist")
(define export-format #f)
(define destination #f)
(define site #f)
(define hosts '())
(define-runtime-path exporter "../tools/export-book.mjs")
(command-line
 #:program "raco folio"
 #:once-each
 [("--manifest") path "Book manifest (default: folio.rktd)" (set! manifest path)]
 [("--output") path "Publication directory (default: dist)" (set! output path)]
 [("--format") name "Export format (pdf or epub)" (set! export-format name)]
 [("--destination") path "New file for an export or report" (set! destination path)]
 [("--site") url "Site origin for links (default: the publication CNAME)" (set! site url)]
 #:multi
 [("--check-host") host "Probe external links to this HTTPS host (repeatable)" (set! hosts (cons host hosts))]
 #:args (command)
 (case (string->symbol command)
   [(build) (build-book manifest output)]
   [(check) (check-book manifest output)]
   [(export)
    (unless (and (member export-format '("pdf" "epub")) destination)
      (raise-user-error 'folio "export requires --format pdf|epub and --destination <file>"))
    (define node (find-executable-path "node"))
    (unless node (raise-user-error 'folio "export requires Node.js and the optional export tools"))
    (unless (system* node exporter export-format output destination)
      (raise-user-error 'folio "export failed"))]
   [(links)
    (unless destination
      (raise-user-error 'folio "links requires --destination <file.json>"))
    (define origin (or site (canonical-site output)
                       (raise-user-error 'folio "links requires --site or a CNAME in the publication")))
    (write-link-report output destination origin (reverse hosts))]
   [else (raise-user-error 'folio "unknown command ~a; use build, check, export or links" command)]))
