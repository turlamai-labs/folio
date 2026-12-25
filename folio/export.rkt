#lang racket/base
;; Whole-book export: assemble the rendered chapters into one document and
;; print it to PDF with the system Chromium-based browser, or convert that
;; document to EPUB 3 with Pandoc.
(require html json net/base64 net/url racket/file racket/format racket/list racket/path
         racket/port racket/runtime-path racket/set racket/string racket/system xml)
(provide export-book)

(define-runtime-path print-style "../tools/print.css")

(define (check condition message . args)
  (unless condition (apply error 'folio message args)))

(define index-pattern #px"(?s:^window[.]BOOK_CONFIG = (.*?);\nwindow[.]BOOK_CHAPTERS = (.*);\\s*$)")

;; Chapter pages are loaded by route, so their links resolve against a
;; placeholder origin that never leaves the publication.
(define origin "https://publication.invalid/")

(define (canonical-origin root)
  (define cname (build-path root "CNAME"))
  (and (file-exists? cname)
       (let ([domain (string-trim (file->string cname))])
         (and (regexp-match? #px"^[a-z0-9.-]+[.][a-z]+$" domain) (string-append "https://" domain "/")))))

(define (read-index root)
  (define index (regexp-match index-pattern (file->string (build-path root "chapters.js"))))
  (check index "Publication has no Folio chapter index")
  (values (string->jsexpr (cadr index)) (string->jsexpr (caddr index))))

;; Route of a chapter URL as a path inside the publication.
(define (route->path root url)
  (define file (simplify-path (path->complete-path (string-append (string-trim url "/" #:left? #t #:right? #f)
                                                                 (if (string-suffix? url "/") "index.html" ""))
                                            root)
                             #f))
  (check (string-prefix? (path->string file) (path->string (simplify-path root #f)))
         "Chapter route outside the publication: ~a" url)
  file)

;; Constructors without source locations.
(define (make-node name attributes content) (element #f #f name attributes content))
(define (attr name value) (attribute #f #f name value))
(define (make-text string) (pcdata #f #f string))
(define (raw string) (cdata #f #f string))

;; ---- Element helpers ----

(define (attribute-value-of element name)
  (define a (findf (lambda (a) (eq? (attribute-name a) name)) (element-attributes element)))
  (and a (attribute-value a)))

(define (set-attributes element replacements)
  (make-node (element-name element)
           (append (filter values
                           (for/list ([name (in-list (hash-keys replacements))])
                             (define value (hash-ref replacements name))
                             (and value (attr name value))))
                   (filter (lambda (a) (not (hash-has-key? replacements (attribute-name a))))
                           (element-attributes element)))
           (element-content element)))

(define (remove-attributes element . names)
  (make-node (element-name element)
           (filter (lambda (a) (not (member (attribute-name a) names))) (element-attributes element))
           (element-content element)))

;; Rebuild an element tree bottom up; `transform` receives a copy whose
;; children were already transformed.
(define (map-content element transform)
  (define (walk node)
    (if (element? node)
        (transform (make-node (element-name node) (element-attributes node) (map walk (element-content node))))
        node))
  (walk element))

;; Elements in document order.
(define (descendants node)
  (if (element? node) (cons node (append-map descendants (element-content node))) '()))

(define (element-with-id element id)
  (findf (lambda (node) (equal? (attribute-value-of node 'id) id)) (descendants element)))

;; ---- Chapter assembly ----

;; The manuscript of one chapter page: the main element without the reader's
;; controls, plus the language of the page.
(define (manuscript html)
  (define document (read-html-as-xml (open-input-string html)))
  (define html-element (findf (lambda (node) (and (element? node) (eq? (element-name node) 'html)))
                             (append-map descendants document)))
  (define main (findf (lambda (node) (and (element? node) (eq? (element-name node) 'main)))
                      (if html-element (descendants html-element) '())))
  (check main "Missing manuscript in a chapter page")
  (define search (element-with-id main "book-search"))
  (define disclosure
    (and search (findf (lambda (node)
                         (and (element? node) (eq? (element-name node) 'details)
                              (element-with-id node "book-search")))
                       (descendants main))))
  (define (control? node)
    (or (eq? node (element-with-id main "chapter-nav"))
        (eq? node disclosure)
        (and (element? node) (eq? (element-name node) 'script))))
  (define (first-child nodes)
    (findf element? nodes))
  (define leading-nav
    (let ([node (first-child (element-content main))])
      (and node (eq? (element-name node) 'nav) node)))
  (define content
    (filter (lambda (node)
              (and (not (eq? node leading-nav)) (not (and (element? node) (control? node)))))
            (element-content main)))
  (values (make-node 'main '() content)
          (or (and html-element (attribute-value-of html-element 'lang)) "zh-CN")))

;; IDs of the assembled book are unique across chapters. Each former ID
;; remembers the new one so links keep working.
(define (number-ids main number)
  (define prefix (format "chapter-~a" number))
  (define used (mutable-set prefix))
  (define anchors (make-hash))
  (define seen-heading #f)
  (define (remember previous next) (unless (hash-has-key? anchors previous) (hash-set! anchors previous next)))
  (define (renumber node)
    (define previous (attribute-value-of node 'id))
    (cond
      [(and (not seen-heading) (eq? (element-name node) 'h1))
       (set! seen-heading #t)
       (when previous (remember previous prefix))
       (set-attributes node (hash 'id prefix))]
      [(not previous) node]
      [else
       (define next
         (let loop ([candidate (string-append prefix "-" previous)])
           (if (set-member? used candidate) (loop (string-append candidate "-")) candidate)))
       (set-add! used next)
       (remember previous next)
       (set-attributes node (hash 'id next))]))
  (define numbered (map-content main renumber))
  (check seen-heading "Missing chapter title")
  (values numbered anchors))

;; Links to chapters become anchors into the assembled book; other site links
;; keep the canonical address when the publication declares one.
(define (rewrite-links main url routes canonical)
  (define base (string->url (string-append origin url)))
  (define (rewrite node)
    (define href (and (eq? (element-name node) 'a) (attribute-value-of node 'href)))
    (cond
      [(not href) node]
      [else
       (define target (combine-url/relative base href))
       (define next (and target (route-lookup routes (url->route target))))
       (cond
         [next
          (define fragment (url-fragment target))
          (set-attributes node (hash 'href (string-append "#" (or (and fragment (hash-ref (hash-ref next 'anchors) fragment #f))
                                                                 (hash-ref next 'id)))))]
         [(and target canonical)
          (define site (string->url canonical))
          (set-attributes
           node
           (hash 'href (url->string (make-url (url-scheme site) #f #f (url-host site) (url-port site)
                                              (url-path target) (url-query target) (url-fragment target)))))]
         [else (remove-attributes node 'href)])]))
  (map-content main rewrite))

(define (url->route target)
  (string-append "/" (string-join (map path/param-path (url-path target)) "/")))

;; Images stay local and are addressed by their publication path.
(define (rewrite-images main url)
  (define base (string->url (string-append origin url)))
  (define (rewrite node)
    (cond
      [(not (element? node)) node]
      [(eq? (element-name node) 'picture)
       (make-node 'picture (element-attributes node)
                 (filter (lambda (child) (not (and (element? child) (eq? (element-name child) 'source))))
                         (element-content node)))]
      [else
       (define src (and (eq? (element-name node) 'img) (attribute-value-of node 'src)))
       (cond
         [(not src) node]
         [else
          (define target (combine-url/relative base src))
          (check (and target (equal? (url-scheme target) "https") (equal? (url-host target) "publication.invalid"))
                 "Export requires a local copy of image ~a" src)
          (remove-attributes (set-attributes node (hash 'src (string-join (map path/param-path (url-path target)) "/")))
                             'srcset 'loading)])]))
  (map-content main rewrite))

;; Every disclosure is opened so the book shows its content.
(define (open-disclosures main)
  (map-content main (lambda (node)
                      (if (and (element? node) (eq? (element-name node) 'details))
                          (set-attributes node (hash 'open "open"))
                          node))))

;; One assembled chapter.
(struct chapter (title url id lang main anchors) #:transparent)

(define (assemble root entries canonical)
  (define routes
    (for/hash ([entry (in-list entries)] [index (in-naturals)])
      (define url (hash-ref entry 'url))
      (values (string-append "/" url)
              (make-hasheq (list (cons 'id (format "chapter-~a" (add1 index))) (cons 'url url) (cons 'anchors #f))))))
  (define numbered
    (for/list ([entry (in-list entries)] [index (in-naturals)])
      (define-values (main lang) (manuscript (file->string (route->path root (hash-ref entry 'url)))))
      (define-values (renamed anchors) (number-ids main (add1 index)))
      (hash-set! (hash-ref routes (string-append "/" (hash-ref entry 'url))) 'anchors anchors)
      (chapter (hash-ref entry 'title) (hash-ref entry 'url) (format "chapter-~a" (add1 index)) lang renamed anchors)))
  (for/list ([item (in-list numbered)])
    (struct-copy chapter item
                 [main (open-disclosures
                        (rewrite-images (rewrite-links (chapter-main item) (chapter-url item) routes canonical)
                                        (chapter-url item)))])))

;; A chapter with a directory route also answers under its index page.
(define (route-lookup routes route)
  (or (hash-ref routes route #f)
      (hash-ref routes (if (string-suffix? route "/") (string-append route "index.html") #f) #f)))

;; The assembled book as one HTML page.
(define (page-document config chapters format)
  (define pdf? (string=? format "pdf"))
  (define lang (or (hash-ref config 'lang #f) (chapter-lang (car chapters)) "zh-CN"))
  (define (text . strings) (map make-text strings))
  (define (cover-item item)
    (define link (make-node 'a (list (attr 'href (string-append "#" (chapter-id item))))
                            (text (chapter-title item))))
    (make-node 'li '() (list link)))
  (define cover
    (if pdf?
        (let* ([title (make-node 'div (list (attr 'class "print-book-title")) (text (hash-ref config 'title)))]
               [author (hash-ref config 'author #f)]
               [author-node (and author (make-node 'p '() (text author)))]
               [toc (make-node 'ol '() (map cover-item chapters))]
               [content (if author-node (list title author-node toc) (list title toc))])
          (list (make-node 'header (list (attr 'class "print-cover")) content)))
        '()))
  (define style-node
    (and pdf? (make-node 'style '() (list (raw (file->string print-style))))))
  (define head-content
    (append (list (make-node 'meta (list (attr 'charset "utf-8")) (list (make-text "")))
                  (make-node 'title '() (text (hash-ref config 'title))))
            (if style-node (list style-node) '())))
  (define head (make-node 'head '() head-content))
  (define sections
    (for/list ([item (in-list chapters)])
      (make-node 'section (list (attr 'class "print-chapter")) (list (chapter-main item)))))
  (define body (make-node 'body '() (append cover sections)))
  (define document (make-node 'html (list (attr 'lang lang)) (list head body)))
  (string-append "<!doctype html>"
                 (with-output-to-string (lambda () (write-xml/content document)))))
;; ---- PDF through the system browser ----
;; The `cdp` package is needed by PDF export only.
(define (cdp name)
  (with-handlers ([exn:fail? (lambda (_)
                               (raise-user-error 'folio "PDF export needs the cdp package; run scripts/install"))])
    (dynamic-require (collection-file-path "main.rkt" "cdp") name)))

;; Print the assembled page with the system Chromium-based browser. The page
;; is shown at the publication root so that local images load.
(define (print-pdf! html root destination)
  (define with-cdp (cdp 'with-cdp))
  (define navigate (cdp 'cdp-navigate))
  (define call (cdp 'cdp-call))
  (define wait (cdp 'cdp-wait))
  ;; The sandbox is unavailable in some containers that run the exporter.
  (with-cdp #:args '("--no-sandbox")
   (lambda (c)
     (define frame (navigate c (url->string (path->url (build-path root "index.html")))))
     (call c "Page.setDocumentContent" (hasheq 'frameId frame 'html html))
     (wait c "document.readyState === 'complete' && [...document.images].every(i => i.complete) && document.fonts.status === 'loaded'")
     (define data (hash-ref (call c "Page.printToPDF"
                                  (hasheq 'preferCSSPageSize #t 'generateTaggedPDF #t 'generateDocumentOutline #t))
                            'data #f))
     (check (string? data) "The browser returned no PDF")
     (with-output-to-file destination #:exists 'error
       (lambda () (write-bytes (base64-decode (string->bytes/latin-1 data))))))))

;; ---- EPUB through Pandoc ----

(define (convert-epub! html config lang root destination scratch)
  (define pandoc (or (and (getenv "FOLIO_PANDOC") (find-executable-path (getenv "FOLIO_PANDOC")))
                     (find-executable-path "pandoc")))
  (check pandoc "EPUB export needs Pandoc 3.8.3")
  (define version (first (string-split (with-output-to-string (lambda () (system* pandoc "--version"))) "\n")))
  (check (equal? version "pandoc 3.8.3") "EPUB export requires Pandoc 3.8.3")
  (define input (build-path scratch "book.html"))
  (display-to-file html input #:exists 'truncate/replace)
  (unless (apply system* pandoc
                 (append '("--from=html" "--to=epub3" "--split-level=1" "--toc-depth=2" "--syntax-highlighting=none")
                         (list (string-append "--metadata=title:" (hash-ref config 'title))
                               (string-append "--metadata=lang:" lang))
                         (if (hash-ref config 'author #f) (list (string-append "--metadata=author:" (hash-ref config 'author))) '())
                         (list (string-append "--resource-path=" (path->string (simplify-path root #f)))
                               (string-append "--output=" (path->string destination))
                               (path->string input))))
    (raise-user-error 'folio "Pandoc failed")))

;; ---- Entry ----

;; Assemble the built publication at `root` into one file at `destination`.
(define (export-book root format destination)
  (define-values (config entries) (read-index root))
  (check (hash-ref config 'title #f) "Publication has no title")
  (check (pair? entries) "Publication has no chapters")
  (define chapters (assemble root entries (canonical-origin root)))
  (define html (page-document config chapters format))
  (cond
    [(string=? format "pdf") (print-pdf! html root destination)]
    [else
     (define scratch (make-temporary-file "folio-export-~a" 'directory))
     (dynamic-wind void
                   (lambda () (convert-epub! html config (chapter-lang (car chapters)) root destination scratch))
                   (lambda () (delete-directory/files scratch)))])
  (printf "Exported ~a\n" destination))

(module+ test
  (require rackunit)
  (define page
    (string-append "<!doctype html><html lang=\"zh-CN\"><body data-chapter=\"true\">"
                   "<main><nav aria-label=\"x\"><a href=\"../index.html\">up</a></nav>"
                   "<h1 id=\"intro\">Intro</h1><p id=\"p1\" data-passage=\"1\">A <a href=\"../ch/02.html#old\">next</a> "
                   "<a href=\"../other.html\">other</a><a href=\"#p1\">self</a></p>"
                   "<details><summary>s</summary><p>hidden</p></details>"
                   "<nav id=\"chapter-nav\"></nav>"
                   "<details><summary>search</summary><input id=\"book-search\"></details>"
                   "<script>1</script></main></body></html>"))
  (define-values (main lang) (manuscript page))
  (check-equal? lang "zh-CN")
  (define names (map element-name (filter element? (element-content main))))
  (check-equal? names '(h1 p details))
  (define-values (numbered anchors) (number-ids main 2))
  (check-equal? (hash-ref anchors "intro") "chapter-2")
  (check-equal? (hash-ref anchors "p1") "chapter-2-p1")
  (define routes (make-hash '(("/ch/01.html" . #f))))
  (hash-set! routes "/ch/01.html" (make-hasheq '((id . "chapter-1") (anchors . #hasheq((old . "chapter-1-old"))))))
  (hash-set! routes "/ch/02.html" (make-hasheq '((id . "chapter-2") (anchors . #hasheq()))))
  (define linked (rewrite-links numbered "ch/01.html" routes #f))
  (define hrefs (map (lambda (n) (attribute-value-of n 'href))
                     (filter (lambda (n) (and (element? n) (eq? (element-name n) 'a))) (descendants linked))))
  (check-equal? hrefs '("#chapter-2" #f "#chapter-1"))
  (define opened (open-disclosures linked))
  (check-equal? (attribute-value-of (findf (lambda (n) (and (element? n) (eq? (element-name n) 'details))) (descendants opened)) 'open) "open")
  (define book (page-document (hash 'title "Book" 'author "Author")
                              (list (chapter "One" "ch/01.html" "chapter-1" "zh-CN" opened (hash)))
                              "pdf"))
  (check-true (string-prefix? book "<!doctype html><html lang=\"zh-CN\">"))
  (check-true (string-contains? book "<header class=\"print-cover\">"))
  (check-true (string-contains? book "<ol><li><a href=\"#chapter-1\">One</a></li></ol>"))
  (check-true (string-contains? book "<section class=\"print-chapter\"><main><h1 id=\"chapter-2\">"))
  (check-false (string-contains? book "chapter-nav"))
  (check-false (string-contains? book "book-search"))

  ;; A whole publication assembles through the chapter index.
  (define site (make-temporary-file "folio-site-~a" 'directory))
  (display-to-file (string-append "window.BOOK_CONFIG = {\"title\":\"T\"};\nwindow.BOOK_CHAPTERS = ["
                                  "{\"title\":\"One\",\"url\":\"ch/01.html\"},{\"title\":\"Two\",\"url\":\"ch/02.html/\"}];\n")
                   (build-path site "chapters.js"))
  (make-directory* (build-path site "ch" "02.html"))
  (display-to-file page (build-path site "ch" "01.html"))
  (display-to-file (string-replace page "zh-CN" "en") (build-path site "ch" "02.html" "index.html"))
  (define chapters (assemble site (list (hash 'url "ch/01.html" 'title "One") (hash 'url "ch/02.html/" 'title "Two")) #f))
  (check-equal? (map chapter-id chapters) '("chapter-1" "chapter-2"))
  (check-equal? (chapter-lang (second chapters)) "en")
  (delete-directory/files site))
