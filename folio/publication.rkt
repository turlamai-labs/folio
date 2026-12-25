#lang racket/base
(require json net/uri-codec racket/file racket/list racket/path racket/runtime-path racket/set racket/string
         "tables.rkt" "private/passages.rkt")
(provide publication-root write-chapter-index markdown-chapter markdown-chapters html-escape static-directory
         grouped-directory url-prefix write-chapter-templates! redirect-page
         build-book check-book check check-static-directory check-directory-page chapter-template)

(define publication-root (make-parameter #f))
(define-runtime-path assets "assets")

(define (check condition message . args)
  (unless condition (apply error 'folio message args)))

(define (html-escape text)
  (for/fold ([value text]) ([replacement (in-list '(("&" . "&amp;") ("<" . "&lt;")
                                                     (">" . "&gt;") ("\"" . "&quot;")))])
    (string-replace value (car replacement) (cdr replacement))))

(define (static-directory entries [prefix ""])
  (string-append
   "<ol>"
   (apply string-append
          (for/list ([entry (in-list entries)])
            (format "<li><a href=\"~a\">~a</a></li>"
                    (html-escape (string-append prefix (hash-ref entry 'url)))
                    (html-escape (hash-ref entry 'title)))))
   "</ol>"))

;; A directory outline contains chapter slugs or (list title children) groups.
;; Route shape, taxonomy and order belong to the manuscript repository.
(define (grouped-directory entries outline [prefix ""])
  (define (label? v) (and (string? v) (not (string=? (string-trim v) ""))))
  (define by-slug (for/hash ([entry (in-list entries)])
                    (values (hash-ref entry 'slug) entry)))
  (check (= (hash-count by-slug) (length entries)) "Duplicate entry slug")
  (define (slugs nodes)
    (check (and (list? nodes) (pair? nodes)) "Empty or invalid directory group")
    (append-map
     (lambda (node)
       (cond [(string? node) (list node)]
             [(and (list? node) (= (length node) 2) (label? (car node)))
              (slugs (cadr node))]
             [else (error 'folio "Invalid directory node: ~e" node)]))
     nodes))
  (define assigned (slugs outline))
  (check (equal? (sort assigned string<?) (sort (hash-keys by-slug) string<?))
         "Grouped directory must contain each chapter exactly once")
  (define (render nodes)
    (string-append
     "<ul class=\"folio-directory-tree\">"
     (apply string-append
            (for/list ([node (in-list nodes)])
              (if (string? node)
                  (let ([entry (hash-ref by-slug node)])
                    (format "<li><a href=\"~a\">~a</a></li>"
                            (html-escape (string-append prefix (hash-ref entry 'url)))
                            (html-escape (hash-ref entry 'title))))
                  (format "<li><details><summary>~a（~a 章）</summary>~a</details></li>"
                          (html-escape (car node))
                          (length (slugs (cadr node)))
                          (render (cadr node))))))
     "</ul>"))
  (render outline))

(define (chapter-template title prefix slug #:lang [lang "zh-CN"] #:icon [icon #f])
  (format #<<HTML
<!doctype html>
<html lang="~a">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>~a</title>~a
<link rel="stylesheet" href="~astyle.css">
</head>
<body data-chapter="true" data-root="~a"~a>
<main><nav aria-label="书籍导航"><a href="~aindex.html">返回目录</a></nav>
◊(->html doc)
<nav id="chapter-nav" aria-label="章节翻页"></nav>
<details><summary>全书目录与搜索</summary><label for="book-search">搜索全书</label><input id="book-search" type="search"><p id="book-count" role="status"></p><nav id="book-toc" aria-label="章节目录"></nav></details>
</main>
<script src="~achapters.js" charset="utf-8" defer></script>
<script src="~areader.js" charset="utf-8" defer></script>
</body>
</html>
HTML
          (html-escape lang) (html-escape title)
          (if icon (format "<link rel=\"icon\" href=\"~a\" type=\"image/svg+xml\">" (html-escape icon)) "")
          prefix prefix (if slug (format " data-slug=\"~a\"" (html-escape slug)) "")
          prefix prefix prefix))

;; Path prefix from a chapter page back to the publication root. Each
;; directory of the chapter URL contributes one level, for example
;; "book/part/chapter/3/" or "ch/01.html".
(define (url-prefix url)
  (define clean (string-trim (string-replace url "\\" "/") "/" #:left? #t #:right? #f))
  (apply string-append
         (make-list (count (lambda (c) (char=? c #\/)) (string->list clean)) "../")))

(define (chapter-directory root entry)
  (define url (hash-ref entry 'url))
  (if (string-suffix? url "/")
      (build-path root url)
      (let ([dir (path-only url)])
        (if dir (build-path root dir) root))))

;; One reader template per chapter directory. A directory that holds a single
;; chapter records its slug for reading state and may receive HTML before the
;; manuscript; shared directories omit the slug and the reader derives the
;; identity from the location.
(define (write-chapter-templates! entries title
                                  #:lang [lang "zh-CN"] #:icon [icon #f]
                                  #:before-body [before-body (lambda (entry) "")])
  (define root (publication-root))
  (check (pair? entries) "No chapters to template")
  (define by-directory
    (for/hash ([entry (in-list entries)])
      (define directory (chapter-directory root entry))
      (values directory
              (filter (lambda (other) (equal? (chapter-directory root other) directory))
                      entries))))
  (for ([(directory members) (in-hash by-directory)])
    (define prefixes (remove-duplicates (map (lambda (entry) (url-prefix (hash-ref entry 'url))) members)))
    (check (= 1 (length prefixes)) "Chapters in ~a need the same asset prefix" directory)
    (define single (and (= 1 (length members)) (car members)))
    (define template
      (string-replace (chapter-template title (car prefixes)
                                        (and single (hash-ref single 'slug))
                                        #:lang lang #:icon icon)
                      "◊(->html doc)"
                      (string-append (if single (before-body single) "") "◊(->html doc)")))
    (display-to-file template (build-path directory "template.html") #:exists 'truncate/replace)))

(define (markdown-chapter source slug url target #:publication-text [adapt values])
  (define raw (file->string source))
  (define heading (regexp-match #px"(?m:^# +([^\r\n]+))" raw))
  (check heading "Missing chapter title in ~a" source)
  (make-parent-directory* target)
  (display-to-file
   (string-append "#lang pollen\n"
                  (string-replace (publication-tables (adapt raw)) "◊" "◊|\"◊\"|"))
   target #:exists 'truncate/replace)
  (hasheq 'slug slug 'url url 'source (path->string source)
          'title (string-trim (cadr heading)) 'text raw))

;; Stage every source in `directory` whose name matches `pattern`, ordered by
;; `sort-key` and `less?`. The book decides the route of each slug, where the
;; Pollen source is written and how the render text is adapted.
(define (markdown-chapters directory
                          #:pattern [pattern #px"[.]md$"]
                          #:sort-key [sort-key path->string]
                          #:less? [less? string<?]
                          #:url [->url (lambda (source slug) (string-append slug ".html"))]
                          #:target [->target (lambda (source slug url)
                                               (build-path (publication-root) (string-append url ".pmd")))]
                          #:publication-text [adapt (lambda (source slug text) text)])
  (define sources
    (sort (filter (lambda (p) (regexp-match? pattern (path->string p)))
                  (directory-list directory))
          less? #:key sort-key))
  (for/list ([source (in-list sources)])
    (define slug (path->string (path-replace-extension source #"")))
    (define url (->url source slug))
    (markdown-chapter (build-path directory source) slug url (->target source slug url)
                      #:publication-text (lambda (text) (adapt source slug text)))))

(define (write-chapter-index config entries)
  (call-with-output-file (build-path (publication-root) "chapters.js")
    (lambda (out)
      (display "window.BOOK_CONFIG = " out)
      (write-json config out)
      (display ";\nwindow.BOOK_CHAPTERS = " out)
      (write-json entries out)
      (display ";\n" out))
    #:exists 'truncate/replace))

(define (target-path root page url)
  (define clean (uri-decode (car (regexp-split #rx"[?#]" url))))
  (simplify-path
   (if (string-prefix? clean "/")
       (build-path root (substring clean 1))
       (build-path (path-only page) clean))
   #f))

(define (published? path)
  (or (file-exists? path) (file-exists? (build-path path "index.html"))))

(define (chapter-file root entry)
  (define route (hash-ref entry 'url))
  (build-path root (if (string-suffix? route "/") (string-append route "index.html") route)))

;; ---- Manifest features: directory, redirects and legacy anchors ----

;; Route of `to` as written from the page at `from`, both relative to the
;; publication root.
(define (relative-route from to)
  (define (components route) (string-split (string-replace route "\\" "/") "/"))
  (define source (drop-right (components from) 1))
  (define target (components to))
  (define common
    (let loop ([a source] [b target])
      (if (and (pair? a) (pair? b) (equal? (car a) (car b)))
          (add1 (loop (cdr a) (cdr b)))
          0)))
  (string-append
   (string-join (append (make-list (- (length source) common) "..")
                        (drop target common))
                "/")
   (if (string-suffix? to "/") "/" "")))

(define (redirect-page from to)
  (define relative (html-escape (relative-route from to)))
  (format "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0;url=~a\"><link rel=\"canonical\" href=\"/~a\"><title>章节已迁移</title></head><body><p>章节已迁移。<a href=\"~a\">继续阅读</a></p></body></html>"
          relative
          (html-escape (string-trim to "/" #:left? #t))
          relative))

;; Normalized (from . to) pairs from the manifest, in manifest order.
(define (redirect-table config)
  (define redirects (hash-ref config 'redirects '()))
  (check (list? redirects) "redirects must be a list of (from . to) pairs")
  (for/list ([pair (in-list redirects)])
    (define to (if (and (pair? (cdr pair)) (null? (cddr pair))) (cadr pair) (cdr pair)))
    (check (and (pair? pair) (string? (car pair)) (string? to)
                (not (string-prefix? (car pair) "/")) (not (string-prefix? to "/")))
           "Invalid redirect: ~e" pair)
    (cons (car pair) to)))

;; Chapter index keys are symbols, like the JSON reader produces them.
(define (redirects->hash redirects)
  (for/hasheq ([pair (in-list redirects)]) (values (string->symbol (car pair)) (cdr pair))))

(define (write-redirect-pages! root config)
  (for ([pair (in-list (redirect-table config))])
    (define target (build-path root (car pair)))
    (check (not (published? target)) "Redirect would replace a published page: ~a" (car pair))
    (make-parent-directory* target)
    (display-to-file (redirect-page (car pair) (cdr pair)) target #:exists 'truncate/replace)))

(define (check-redirects! root config)
  (define table (redirect-table config))
  (unless (null? table)
    (define-values (indexed _) (read-chapter-index root))
    (check (equal? (hash-ref indexed 'redirects #f) (redirects->hash table))
           "Chapter index does not carry the manifest redirects"))
  (for ([pair (in-list table)])
    (define page (build-path root (car pair)))
    (check (file-exists? page) "Missing redirect page ~a" (car pair))
    (check (equal? (file->bytes page)
                   (string->bytes/utf-8 (redirect-page (car pair) (cdr pair))))
           "Redirect page differs from the manifest: ~a" (car pair))
    (check (published? (build-path root (cdr pair)))
           "Redirect target is not published: ~a -> ~a" (car pair) (cdr pair))))

;; A `<!-- STATIC_TOC -->` marker in a staged Pollen page or template receives
;; the grouped directory of the whole book.
(define (inject-directories! root entries outline)
  (define (candidate? p)
    (or (regexp-match? #rx"[.]html[.]pm$" (path->string p))
        (equal? (file-name-from-path p) (string->path "template.html"))))
  (for ([page (in-list (find-files candidate? root))])
    (define text (file->string page))
    (when (string-contains? text "<!-- STATIC_TOC -->")
      (display-to-file
       (string-replace text "<!-- STATIC_TOC -->"
                       (grouped-directory entries outline
                                          (url-prefix (path->string (find-relative-path root page)))))
       page #:exists 'truncate/replace))))

;; Hidden anchors keep addresses of headings that a manuscript no longer has.
;; An anchor that names an existing ID is left to that element.
(define (add-anchors html-bytes anchors)
  (if (null? anchors)
      html-bytes
      (let* ([text (bytes->string/utf-8 html-bytes)]
             [opening (regexp-match-positions #px"<main(?:\\s[^>]*)?>" text)])
        (check opening "Missing manuscript container for legacy anchors")
        (define present
          (list->set (regexp-match* #px"id=\"([^\"]*)\"" text #:match-select cadr)))
        (define insertion
          (apply string-append
                 (for/list ([id (in-list (remove-duplicates anchors))]
                            #:unless (set-member? present (html-escape id)))
                   (format "<span id=\"~a\" aria-hidden=\"true\" style=\"display:block\"></span>\n"
                           (html-escape id)))))
        (define at (cdr (car opening)))
        (bytes-append (string->bytes/utf-8 (substring text 0 at))
                      (string->bytes/utf-8 insertion)
                      (string->bytes/utf-8 (substring text at))))))

(define (check-anchors! page html slug anchors)
  (for ([id (in-list anchors)])
    (define marker (format "id=\"~a\"" (html-escape id)))
    (check (= 1 (length (regexp-match* (regexp (regexp-quote marker)) html)))
           "Missing or duplicate legacy anchor ~a in ~a" id page)))

;; The published homepage directory must be the render of the book outline.
(define (check-directory-page root entries outline)
  (define home (file->string (build-path root "index.html")))
  (define toc (regexp-match #px"(?s:<nav id=\"book-toc\"[^>]*>(.*?)</nav>)" home))
  (check toc "Missing static homepage directory")
  (check (equal? (cadr toc) (grouped-directory entries outline))
         "Published directory differs from the book outline")
  (cadr toc))

(define (check-static-directory root entries)
  (define home (file->string (build-path root "index.html")))
  (define toc (regexp-match #px"(?s:<nav id=\"book-toc\"[^>]*>(.*?)</nav>)" home))
  (check toc "Missing static homepage directory")
  (for ([entry (in-list entries)])
    (define url (hash-ref entry 'url))
    (check (string-contains? (cadr toc) (format "href=\"~a\"" (html-escape url)))
           "Missing homepage chapter link: ~a" url)))

;; Data named by the manifest, read relative to the manuscript root when it is
;; a file, or taken as-is.
(define (read-layout config)
  (define (read-data key)
    (define value (hash-ref config key #f))
    (if (string? value) (call-with-input-file (path->complete-path value) read) value))
  (hasheq 'directory (read-data 'directory)
          'anchors (or (read-data 'anchors) (hash))))

(define (read-chapter-index root)
  (define index
    (regexp-match #px"(?s:^window[.]BOOK_CONFIG = (.*?);\nwindow[.]BOOK_CHAPTERS = (.*);\\s*$)"
                  (file->string (build-path root "chapters.js"))))
  (check index "Missing chapter index")
  (values (string->jsexpr (cadr index)) (string->jsexpr (caddr index))))

(define (index-rendered-chapters! root config layout)
  (define-values (indexed entries) (read-chapter-index root))
  (define redirects (redirect-table config))
  (define anchors (hash-ref layout 'anchors (hash)))
  ;; A reader that keeps legacy reading state takes the aliases from the
  ;; manifest redirects, so a book names each historical address once.
  (define with-redirects
    (if (null? redirects)
        indexed
        (let ([table (redirects->hash redirects)])
          (define indexed-with-legacy
            (if (hash? (hash-ref indexed 'legacy #f))
                (hash-set indexed 'legacy (hash-set (hash-ref indexed 'legacy) 'aliases table))
                indexed))
          (hash-set indexed-with-legacy 'redirects table))))
  (define reindexed
    (for/list ([entry (in-list entries)])
      (define page (chapter-file root entry))
      (define-values (html passages)
        (index-passages (add-anchors (file->bytes page)
                                     (hash-ref anchors (string->symbol (hash-ref entry 'slug)) '()))))
      (display-to-file html page #:exists 'truncate/replace #:mode 'binary)
      (hash-set entry 'passages passages)))
  (write-chapter-index with-redirects reindexed))

(define (validate-chapters root chapter-link? layout)
  (define-values (_config entries) (read-chapter-index root))
  (check (pair? entries) "Empty chapter index")
  (define slugs (map (lambda (entry) (hash-ref entry 'slug)) entries))
  (define urls (map (lambda (entry) (hash-ref entry 'url)) entries))
  (check (not (check-duplicates slugs)) "Duplicate chapter slug")
  (check (not (check-duplicates urls)) "Duplicate chapter URL")
  (define anchors (hash-ref layout 'anchors (hash)))
  (define table-total
    (for/sum ([entry (in-list entries)])
      (define source (hash-ref entry 'source))
      (define text (file->string source))
      (define page (chapter-file root entry))
      (check (equal? text (hash-ref entry 'text)) "Stale search index for ~a" source)
      (define html (file->string page))
      (define-values (_anchored passages) (index-passages (string->bytes/utf-8 html)))
      (check (equal? passages (hash-ref entry 'passages)) "Stale passage index for ~a" source)
      (check (and (string-contains? html "data-chapter=\"true\"")
                  (string-contains? html "id=\"chapter-nav\"")
                  (regexp-match? #px"<h1(?:\\s|>)" html))
             "Missing reader shell or chapter heading in ~a" page)
      (define refs (regexp-match* #px"(?:href|src)=\"([^\"]+)\"" html #:match-select cadr))
      (for ([asset (in-list '("reader.js" "chapters.js" "style.css" "index.html"))])
        (check (and (member (path->string (build-path root asset))
                            (map path->string
                                 (for/list ([ref (in-list refs)]
                                            #:when (regexp-match? #px"^(?:[.][.]/)*(?:reader[.]js|chapters[.]js|style[.]css|index[.]html)$" ref))
                                   (target-path root page ref))))
                    (file-exists? (build-path root asset)))
               "Missing reader reference or asset ~a in ~a; references: ~s" asset page refs))
      (for ([image (in-list (regexp-match* #px"<img\\b[^>]*\\bsrc=\"([^\"]+)\"" html #:match-select cadr))]
            #:unless (regexp-match? #px"^(?:[a-zA-Z][a-zA-Z0-9+.-]*:|//)" image))
        (check (file-exists? (target-path root page image)) "Broken image ~a in ~a" image page))
      (for ([ref (in-list refs)] #:when (chapter-link? ref))
        (check (published? (target-path root page ref)) "Broken chapter link ~a in ~a" ref page))
      (check-anchors! page html (hash-ref entry 'slug)
                      (hash-ref anchors (string->symbol (hash-ref entry 'slug)) '()))
      (define expected (length (regexp-match* #rx"<table>" (publication-tables text))))
      (define actual (length (regexp-match* #px"<table(?:\\s|>)" html)))
      (check (>= actual expected) "Missing rendered tables in ~a (expected ~a, got ~a)" page expected actual)
      expected))
  (check-static-directory root entries)
  (printf "Verified ~a chapters, their source index, reader assets, local links and ~a tables.\n"
          (length entries) table-total)
  entries)

(define (call-with-book manifest proc)
  (define full (path->complete-path manifest))
  (parameterize ([current-directory (path-only full)])
    (define config (call-with-input-file full read))
    (proc config)))

(define (verify! config root)
  (define matcher (hash-ref config 'chapter-link #px"^(?:[.][.]/|/)?ch/"))
  (define layout (read-layout config))
  (define entries (validate-chapters root (lambda (url) (regexp-match? matcher url)) layout))
  (define outline (hash-ref layout 'directory #f))
  (when outline (check-directory-page root entries outline))
  (check-redirects! root config)
  (define verify (hash-ref config 'verify #f))
  (when verify ((dynamic-require (path->complete-path verify) 'verify-book) root entries)))

(define (check-book manifest output)
  (define root (path->complete-path output))
  (call-with-book manifest (lambda (config) (verify! config root))))

(define (copy-entry! source target)
  (make-parent-directory* target)
  (if (directory-exists? source)
      (copy-directory/files source target)
      (copy-file source target #t)))

(define (pollen-input? path)
  (regexp-match? #rx"[.]html[.]pm[d]?$" (path->string path)))

(define (build-book manifest output)
  (define root (simplify-path (path->complete-path output) #f))
  (check (not (or (file-exists? root) (directory-exists? root) (link-exists? root)))
         "Build output already exists: ~a. Choose a fresh directory." root)
  (make-parent-directory* root)
  (define temporary (make-temporary-file ".folio-~a" 'directory (path-only root)))
  (dynamic-wind
    void
    (lambda ()
      (call-with-book
       manifest
       (lambda (config)
         (define layout (read-layout config))
         (parameterize ([publication-root temporary])
           (for ([mapping (in-list (hash-ref config 'files '()))])
             (copy-entry! (car mapping) (build-path temporary (cadr mapping))))
           (for ([asset (in-list '("reader.js" "style.css"))])
             (copy-file (build-path assets asset) (build-path temporary asset)))
           (dynamic-require (path->complete-path (hash-ref config 'stage)) #f)
           (define outline (hash-ref layout 'directory #f))
           (when outline
             (define-values (_ entries) (read-chapter-index temporary))
             (inject-directories! temporary entries outline))
           (write-redirect-pages! temporary config)
           (define render (dynamic-require 'pollen/render 'render-to-file))
           (define setup-root (dynamic-require 'pollen/setup 'current-project-root))
           (parameterize ([current-directory temporary] [setup-root temporary])
             (for ([input (in-list (sort (find-files pollen-input? temporary) path<?))])
               (render input)))
           (index-rendered-chapters! temporary config layout)
           (verify! config temporary)
           (for ([file (in-list (find-files
                               (lambda (path)
                                 (and (file-exists? path)
                                      (or (pollen-input? path)
                                          (equal? (file-name-from-path path) (string->path "template.html")))))
                               temporary))])
             (delete-file file))
           (for ([dir (in-list (find-files
                                (lambda (path)
                                  (and (directory-exists? path)
                                       (member (file-name-from-path path) (list (string->path "compiled")))))
                                temporary #:skip-filtered-directory? #f))])
             (when (directory-exists? dir) (delete-directory/files dir)))
           (display-to-file "" (build-path temporary ".nojekyll") #:exists 'truncate/replace)
           (rename-file-or-directory temporary root)))))
    (lambda ()
      (when (directory-exists? temporary) (delete-directory/files temporary)))))

(module+ test
  (require rackunit)
  (define sample
    (list (hasheq 'slug "a" 'url "a.html" 'title "A & B")
          (hasheq 'slug "b" 'url "b.html" 'title "B < C")))
  (define outline '("a" ("Practice & tools" (("Topic" ("b"))))))
  (define rendered (grouped-directory sample outline "../"))
  (check-true (string-contains? rendered "href=\"../a.html\">A &amp; B"))
  (check-true (string-contains? rendered "href=\"../b.html\">B &lt; C"))
  (check-true (string-contains? rendered "Practice &amp; tools（1 章）"))
  (check-equal? (length (regexp-match* #rx"<details>" rendered)) 2)
  (check-equal? (length (regexp-match* #rx"<a href=" rendered)) 2)
  (check-false (string-contains? (static-directory sample) "<details>"))
  (for ([bad (in-list '(() ("a") ("a" "b" "a") ("a" "unknown")
                       ("a" ("" ("b"))) ("a" ("Empty" ()))
                       ("a" ("Malformed" "b"))))])
    (check-exn exn:fail? (lambda () (grouped-directory sample bad))))
  (check-exn exn:fail? (lambda () (grouped-directory (append sample sample) outline)))

  (check-equal? (url-prefix "ch/01.html") "../")
  (check-equal? (url-prefix "/a/b.html") "../")
  (check-equal? (url-prefix "book/part-1/chapter/3/") "../../../../")
  (check-equal? (url-prefix "book/hello/") "../../")
  (check-equal? (url-prefix "index.html") "")

  (check-equal? (relative-route "ch/06.html" "ch/07.html") "07.html")
  (check-equal? (relative-route "book/preface/index.html" "book/p/chapter/3/")
                "../p/chapter/3/")
  (check-equal? (relative-route "book/p/chapter/3/index.html" "book/p/index.html")
                "../../index.html")
  (define redirected (redirect-page "ch/06.html" "ch/07.html"))
  (check-true (string-contains? redirected "content=\"0;url=07.html\""))
  (check-true (string-contains? redirected "href=\"/ch/07.html\""))
  (check-exn exn:fail? (lambda () (redirect-table (hash 'redirects '(("/a.html" . "b.html"))))))
  (check-exn exn:fail? (lambda () (redirect-table (hash 'redirects '("a.html")))))

  (define anchored
    (add-anchors #"<main><h2>Title</h2><p id=\"keep\">x</p></main>" '("old" "keep")))
  (check-equal? anchored
                #"<main><span id=\"old\" aria-hidden=\"true\" style=\"display:block\"></span>\n<h2>Title</h2><p id=\"keep\">x</p></main>")
  (check-equal? (add-anchors #"<main><p>x</p></main>" '()) #"<main><p>x</p></main>")

  (parameterize ([publication-root (make-temporary-file "folio-~a" 'directory)])
    (define chapters (make-temporary-file "folio-chapters-~a" 'directory))
    (for ([name (in-list '("02-b.md" "01-a.md"))])
      (display-to-file (format "# Title ~a\n\n~a" name name) (build-path chapters name)))
    (define entries
      (markdown-chapters chapters #:url (lambda (source slug) (string-append "ch/" slug ".html"))))
    (check-equal? (map (lambda (entry) (hash-ref entry 'slug)) entries) '("01-a" "02-b"))
    (check-true (file-exists? (build-path (publication-root) "ch" "01-a.html.pmd")))
    (define template (build-path (publication-root) "ch" "template.html"))
    (write-chapter-templates! entries "Book")
    (check-true (string-contains? (file->string template) "data-root=\"../\""))
    (check-false (string-contains? (file->string template) "data-slug"))
    (write-chapter-templates!
     (list (car entries)) "Book" #:icon "/icon.svg"
     #:before-body (lambda (entry) (format "<!-- ~a -->" (hash-ref entry 'slug))))
    (check-true (string-contains? (file->string template) "data-slug=\"01-a\""))
    (check-true (string-contains? (file->string template) "href=\"/icon.svg\""))
    (check-true (string-contains? (file->string template) "<!-- 01-a -->◊(->html doc)")))

  (define home (make-temporary-file "folio-home-~a" 'directory))
  (define entries (list (hasheq 'slug "a" 'url "ch/a.html" 'title "A")))
  (display-to-file (format "<main><nav id=\"book-toc\">~a</nav></main>"
                           (grouped-directory entries '("a")))
                   (build-path home "index.html"))
  (check-directory-page home entries '("a"))
  (check-exn exn:fail? (lambda () (check-directory-page home entries '()))))
