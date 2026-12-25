#lang racket/base
;; Point a book checkout at a Folio commit. Every 40-digit hexadecimal commit
;; on a line that names Folio, inside a workflow, README or script, is replaced.
;; Usage: racket scripts/sync-pins.rkt <book-directory> <folio-commit>
(require racket/file racket/list racket/path racket/string racket/system)

(define (fail message . args) (apply raise-user-error 'sync-pins message args))

(define (arguments)
  (define args (vector->list (current-command-line-arguments)))
  (unless (= 2 (length args)) (fail "usage: sync-pins.rkt <book-directory> <folio-commit>"))
  (unless (regexp-match? #px"^[0-9a-f]{40}$" (cadr args)) (fail "not a full commit: ~a" (cadr args)))
  args)

(define (candidate? path)
  (define relative (string-replace (path->string (find-relative-path (current-directory) path)) "\\" "/"))
  (or (and (string-prefix? relative ".github/workflows/") (string-suffix? relative ".yml"))
      (and (string-prefix? relative "scripts/") (regexp-match? #px"[.](sh|rkt)$" relative))
      (regexp-match? #px"(^|/)README[^/]*[.]md$" relative)))

(define (rewrite-line line commit)
  (if (and (regexp-match? #px"[0-9a-f]{40}" line)
           (or (string-contains? (string-downcase line) "folio")
               (regexp-match? #px"(?i:checkout +--detach)" line)))
      (regexp-replace* #px"[0-9a-f]{40}" line commit)
      line))

(define (update-file path commit)
  (define original (file->string path))
  (define updated (string-join (map (lambda (l) (rewrite-line l commit))
                                    (regexp-split #rx"\n" original))
                               "\n"))
  (unless (string=? original updated)
    (display-to-file updated path #:exists 'truncate/replace)
    (displayln (path->string path))))

(define (main directory commit)
  (parameterize ([current-directory directory])
    (define files (find-files candidate?))
    (unless (pair? files) (fail "no workflow, README or script found in ~a" directory))
    (for-each (lambda (path) (update-file path commit)) files)
    (unless (system* "git" "diff" "--quiet")
      (displayln "changed"))))

(apply main (arguments))
