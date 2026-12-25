#lang racket/base
;; Inventory of external links in a built publication. The report lists every
;; external anchor with the pages that carry it. Network checks are optional
;; and advisory, limited to hosts named by the caller.
(require json net/url net/http-client racket/file racket/format racket/list racket/path
         racket/port racket/set racket/string racket/system xml html)
(provide external-link-report network-target parse-url format-url
         write-link-report canonical-site)

(define redirect-limit 5)
(define timeout-seconds 8)
(define user-agent "RacketBookLinkAudit/1.0")

;; Index of the first occurrence of `c` in `s`, or #f.
(define (string-index s c)
  (for/first ([i (in-range (string-length s))]
              #:when (char=? (string-ref s i) c))
    i))

;; Index of the last occurrence of `c` in `s`, or #f.
(define (string-right-index s c)
  (for/last ([i (in-range (sub1 (string-length s)) -1 -1)]
             #:when (char=? (string-ref s i) c))
    i))

;; Split an absolute HTTP(S) URL into scheme, userinfo, host, port, the path
;; with query and the fragment. The scheme and host are lowercase and a
;; default port is dropped. Returns #f for anything else.
(define (parse-url s)
  (define m (regexp-match #px"^(?i:(https?)://)([^/?#]*)([/?#].*)?$" s))
  (define (port-number port)
    (and (regexp-match? #px"^[0-9]+$" port) (string->number port)))
  (and m
       (let* ([scheme (string-downcase (cadr m))]
              [authority (caddr m)]
              [rest (or (cadddr m) "")]
              [path (car (regexp-split #px"#" rest))]
              [fragment (let ([parts (regexp-split #px"#" rest)])
                          (and (pair? (cdr parts)) (cadr parts)))]
              [at (string-right-index authority #\@)]
              [userinfo (and at (substring authority 0 (add1 at)))]
              [hostport (if at (substring authority (add1 at)) authority)]
              [bracket-close (and (string-prefix? hostport "[") (string-index hostport #\]))]
              [colon (if bracket-close #f (string-right-index hostport #\:))]
              [host (cond [bracket-close (substring hostport 0 (add1 bracket-close))]
                          [colon (substring hostport 0 colon)]
                          [else hostport])]
              [port-text (cond
                           [(not colon) #f]
                           [bracket-close (substring hostport (add1 bracket-close))]
                           [else (substring hostport (add1 colon))])]
              [default (if (string=? scheme "https") "443" "80")]
              [port (and port-text (not (string=? port-text ""))
                         (port-number port-text))])
         (and (not (string=? host ""))
              (or (not port-text) port)
              (or (not port) (<= 0 port 65535))
              (list scheme userinfo (string-downcase host)
                    (and port (not (equal? port-text default)) port)
                    path fragment)))))

(define (format-url parts)
  (apply (lambda (scheme userinfo host port path fragment)
           (string-append scheme "://" (or userinfo "") host
                          (if port (string-append ":" port) "")
                          (if (or (string=? path "") (string-prefix? path "?")) "/" "")
                          path
                          (if fragment (string-append "#" fragment) "")))
         parts))

;; Resolve an href against `base` and normalize it, or #f when malformed.
(define (normalize-url base href)
  (define resolved
    (with-handlers ([exn:fail? (lambda (_) #f)])
      (url->string (combine-url/relative (string->url base) href))))
  (and resolved
       (let ([parts (parse-url resolved)]) (and parts (format-url parts)))))

;; Pages of the publication that carry each external link, in page order.
(define (inventory root site)
  (define pages
    (sort (map (lambda (p) (string-replace (path->string (find-relative-path root p)) "\\" "/"))
               (find-files (lambda (p) (regexp-match? #rx"[.]html$" (path->string p))) root))
          string<?))
  (unless (pair? pages) (error 'folio "no rendered HTML pages in ~a" root))
  (define site-host (list-ref (parse-url site) 2))
  (unless site-host (error 'folio "invalid site origin ~a" site))
  (define refs (make-hash))
  (define malformed '())
  (for ([page (in-list pages)])
    (define document (read-html-as-xml (open-input-string (file->string (build-path root page)))))
    (let walk ([nodes (if (list? document) document (list document))])
      (for ([node (in-list nodes)] #:when (element? node))
        (when (eq? (element-name node) 'a)
          (define href (findf (lambda (a) (eq? (attribute-name a) 'href)) (element-attributes node)))
          (define value (and href (attribute-value href) (string-trim (attribute-value href))))
          (when (and value (not (string=? value "")) (regexp-match? #px"^(?i:https?:|//)" value))
            (define url (normalize-url site value))
            (cond
              [(not url) (set! malformed (cons (hasheq 'href value 'page page) malformed))]
              [(string=? (list-ref (parse-url url) 2) site-host) (void)]
              [else
               (unless (hash-has-key? refs url) (hash-set! refs url (mutable-set)))
               (set-add! (hash-ref refs url) page)])))
        (walk (element-content node)))))
  (hasheq 'html_pages (length pages)
          'links (for/list ([url (in-list (sort (hash-keys refs) string<?))])
                   (hasheq 'url url 'pages (sort (set->list (hash-ref refs url)) string<?)))
          'malformed (reverse malformed)))

;; A fragment-free HTTPS target inside the named hosts, or #f. Credentials,
;; query strings, other ports and other schemes stay out of scope.
(define (network-target url allowed)
  (define parts (parse-url url))
  (and parts
       (string=? (list-ref parts 0) "https")
       (not (second parts))
       (member (list-ref parts 2) allowed)
       (not (list-ref parts 3))
       (not (regexp-match? #px"\\?" (list-ref parts 4)))
       (format-url (list-update (list-update parts 5 (lambda (_) #f)) 4 values))))

;; Status line and header lines of one GET request within the timeout.
;; Returns (list 'error message), #f on timeout, or (list status headers).
(define (request target)
  (define custodian (make-custodian))
  (define reply (make-channel))
  (define parts (parse-url target))
  (parameterize ([current-custodian custodian])
    (thread
     (lambda ()
       (with-handlers ([exn:fail? (lambda (e) (channel-put reply (list 'error (exn-message e))))])
         (define host (list-ref parts 2))
         (define path (let ([p (list-ref parts 4)]) (if (string=? p "") "/" p)))
         (define-values (status-line port)
           (http-sendrecv host 443 (string-append "GET " path " HTTP/1.1")
                          (list (string-append "Host: " host)
                                (string-append "User-Agent: " user-agent)
                                "Connection: close")
                          #:ssl? #t))
         (define headers
           (for/list ([line (in-lines port)] #:break (string=? line "")) line))
         (close-input-port port)
         (channel-put reply (list 'reply status-line headers))))))
  (define result (sync/timeout timeout-seconds reply))
  (custodian-shutdown-all custodian)
  result)

(define (classify status)
  (cond [(<= 200 status 299) "reachable"]
        [(member status '(404 410)) "review-missing"]
        [else "inconclusive"]))

;; Classify one response, or return the redirect to follow.
(define (follow-or-finish reply current allowed)
  (define status-line (cadr reply))
  (define code (string->number (cadr (regexp-match #px"^HTTP/[0-9.]+ ([0-9]{3})" status-line))))
  (define location
    (findf (lambda (line) (regexp-match? #px"(?i:^location:)" line)) (caddr reply)))
  (define next
    (and location (member code '(301 302 303 307 308))
         (with-handlers ([exn:fail:network? (lambda (_) #f)])
           (network-target (normalize-url current (string-trim (substring location 9))) allowed))))
  (cond
    [(not (member code '(301 302 303 307 308)))
     (hasheq 'status (classify code) 'http code 'final_url current)]
    [next (list 'redirect next)]
    [else (hasheq 'status "inconclusive" 'reason "redirect-outside-scope" 'http code)]))

;; Follow redirects while they stay inside the named hosts.
(define (probe target allowed)
  (let loop ([current target] [seen '()] [requests 0])
    (cond
      [(member current seen) (hasheq 'status "inconclusive" 'reason "redirect-loop")]
      [(> requests redirect-limit) (hasheq 'status "inconclusive" 'reason "redirect-limit")]
      [else
       (define reply (request current))
       (define result
         (cond
           [(not reply) (hasheq 'status "inconclusive" 'reason "timeout")]
           [(eq? (car reply) 'error)
            (hasheq 'status "inconclusive" 'reason "network-error" 'detail (cadr reply))]
           [else (follow-or-finish reply current allowed)]))
       (if (and (pair? result) (eq? (car result) 'redirect))
           (loop (cadr result) (cons current seen) (add1 requests))
           result)])))


;; The complete report: the inventory plus, for named hosts, an advisory
;; network result for every link.
(define (external-link-report root site [hosts '()])
  (define report (inventory root site))
  (define cache (make-hash))
  (define links
    (for/list ([link (in-list (hash-ref report 'links))])
      (define target (network-target (hash-ref link 'url) hosts))
      (define result
        (cond [(not target) (hasheq 'status "not-checked")]
              [(hash-has-key? cache target) (hash-ref cache target)]
              [else (define probed (probe target hosts)) (hash-set! cache target probed) probed]))
      (hash-set* link 'result result
                 'fragment_verified (and (not (list-ref (parse-url (hash-ref link 'url)) 5)) #t))))
  (define statuses (map (lambda (link) (hash-ref (hash-ref link 'result) 'status)) links))
  (hash-set* report
             'links links
             'network_hosts (sort (remove-duplicates hosts) string<?)
             'unique_http_requests_targets (hash-count cache)
             'summary
             (for/hash ([status (in-list (sort (remove-duplicates statuses) string<?))])
               (values (string->symbol status) (count (lambda (s) (string=? s status)) statuses)))))

;; Write the report as indented JSON and print a one-line summary.
(define (write-link-report root destination site hosts)
  (define report (external-link-report root site hosts))
  (call-with-output-file destination #:exists 'truncate/replace
    (lambda (out) (write-json report out #:indent 2) (newline out)))
  (eprintf "[external-links] ~a HTML pages; ~a distinct links; ~a malformed; ~a\n"
          (hash-ref report 'html_pages)
          (length (hash-ref report 'links))
          (length (hash-ref report 'malformed))
          (for/list ([status (in-list (sort (hash-keys (hash-ref report 'summary)) string<?))])
            (format "~a=~a" status (hash-ref (hash-ref report 'summary) status))))
  report)

;; The site origin declared by the publication's CNAME file, or #f.
(define (canonical-site root)
  (define cname (build-path root "CNAME"))
  (and (file-exists? cname)
       (let ([domain (string-trim (file->string cname))])
         (and (regexp-match? #px"^[a-z0-9.-]+[.][a-z]+$" domain)
              (string-append "https://" domain "/")))))

(module+ test
  (require rackunit)
  (define parts (parse-url "HTTPS://Example.COM:443/a/b?x=1#f"))
  (check-equal? (format-url parts) "https://example.com/a/b?x=1#f")
  (check-false (parse-url "http://a:b/"))
  (check-false (parse-url "http://a:99999/"))
  (check-false (parse-url "ftp://a/"))
  (check-false (parse-url "http:///x"))
  (check-false (parse-url "/relative/path"))
  (check-equal? (normalize-url "https://book.example/" "../x?a=1") "https://book.example/x?a=1")
  (check-equal? (normalize-url "https://book.example/" "//Other.example/p") "https://other.example/p")
  (check-equal? (normalize-url "https://book.example/" "http://a:bad/") #f)
  (check-equal? (network-target "https://docs.example/a#frag" '("docs.example"))
                "https://docs.example/a")
  (check-false (network-target "https://docs.example/a?x=1" '("docs.example")))
  (check-false (network-target "https://docs.example:8443/" '("docs.example")))
  (check-false (network-target "https://user:pw@docs.example/" '("docs.example")))
  (check-false (network-target "http://docs.example/" '("docs.example")))
  (check-false (network-target "https://else.example/" '("docs.example")))

  (define site (make-temporary-file "folio-site-~a" 'directory))
  (make-directory* (build-path site "ch"))
  (display-to-file (string-append "<html><body><a href=\"https://docs.example/a\">a</a>"
                                  "<a href=\" https://docs.example/a \">dup</a>"
                                  "<a href=\"//other.example/b\">b</a>"
                                  "<a href=\"/local/page\">local</a><a href=\"\">empty</a>"
                                  "<a href=\"https://book.example/\">site</a>"
                                  "<a href=\"https://docs.example/a#part\">frag</a>"
                                  "<a href=\"http://a:bad/\">bad</a>"
                                  "<a href=\"mailto:x@example.org\">mail</a></body></html>")
                   (build-path site "ch" "01.html") #:exists 'truncate/replace)
  (display-to-file "<html><body><a href=\"https://docs.example/a\">a</a></body></html>"
                   (build-path site "index.html"))
  (define report (inventory site "https://book.example/"))
  (check-equal? (hash-ref report 'html_pages) 2)
  (check-equal? (map (lambda (link) (cons (hash-ref link 'url) (hash-ref link 'pages)))
                     (hash-ref report 'links))
                '(("https://docs.example/a" . ("ch/01.html" "index.html"))
                  ("https://docs.example/a#part" . ("ch/01.html"))
                  ("https://other.example/b" . ("ch/01.html"))))
  (check-equal? (map (lambda (bad) (hash-ref bad 'href)) (hash-ref report 'malformed))
                '("http://a:bad/"))

  ;; Without a matching host nothing is probed, and the report still carries
  ;; its summary.
  (define full (external-link-report site "https://book.example/" '("none.example")))
  (check-equal? (hash-ref full 'summary) (hash 'not-checked 3))
  (check-equal? (hash-ref full 'network_hosts) '("none.example"))
  (check-equal? (hash-ref full 'unique_http_requests_targets) 0)
  (check-equal? (map (lambda (link) (hash-ref link 'fragment_verified))
                     (hash-ref full 'links))
                '(#t #f #t))
  (delete-directory/files site))
