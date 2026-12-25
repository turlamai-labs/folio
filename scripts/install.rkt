#lang racket/base
;; Install the locked Folio toolchain into the current Racket installation.
;; Works on every platform; `scripts/install` wraps it for POSIX shells.
(require net/url racket/format racket/path racket/string racket/system)

(define root (simplify-path (build-path (find-system-path 'run-file) 'up 'up)))
(define racket (find-executable-path "racket"))
(define raco (find-executable-path "raco"))

(define (run exe . args)
  (unless (apply system* exe args)
    (raise-user-error 'folio "~a ~a failed" exe (string-join (map ~a args) " "))))

(define (install options . packages)
  (apply run raco "pkg" "install" "--batch" "--no-docs" "--skip-installed"
         (append options packages)))

(unless (equal? (version) "9.3")
  (raise-user-error 'folio "Racket 9.3 is required for the locked toolchain"))

(define catalog
  (url->string (path->url (path->directory-path (build-path root "locks" "catalog")))))
(install (list "--auto" "--catalog" catalog) "pollen" "cdp")

;; The lock check runs in this process: the packages above are already
;; registered with the package manager.
(dynamic-require (build-path root "scripts" "check-lock.rkt") #f)

(install (list "--deps" "fail" "--link" "--name" "folio") root)

;; Collection paths are resolved at startup, so a fresh process must confirm
;; that the linked checkout is the installed Folio.
(run racket "-e"
     (format "(unless (equal? (simplify-path (collection-path \"folio\") #t)
                       (simplify-path (build-path ~s \"folio\") #t))
           (raise-user-error 'folio \"another checkout of Folio is installed; use a fresh PLTUSERHOME\"))"
             (path->string root)))
(displayln (format "Folio installed from ~a" root))
