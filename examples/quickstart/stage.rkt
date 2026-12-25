#lang racket/base
(require racket/file folio/publication)
(define title "用 Racket 出版技术书")
;; Each chapter of `book/` becomes a directory route with its own template.
(define entries
  (markdown-chapters "book"
                     #:url (lambda (source slug) (string-append "book/" slug "/"))
                     #:target (lambda (source slug url)
                                (build-path (publication-root) url "index.html.pmd"))))
(write-chapter-index (hasheq 'id "folio-quickstart" 'title title) entries)
(write-chapter-templates! entries title)
;; The homepage is an ordinary Pollen page with the reader's shell as its
;; template. The manifest's `directory` fills the marker with the grouped
;; directory before rendering.
(display-to-file "#lang pollen\n◊h1{用 Racket 出版技术书}\n◊p{通过两章示例试用目录、全文搜索和阅读设置。}\n"
                 (build-path (publication-root) "index.html.pm"))
(display-to-file
 (string-append "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">"
                "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
                "<title>" title "</title><link rel=\"stylesheet\" href=\"style.css\"></head>"
                "<body><main>◊(apply string-append (map ->html doc))"
                "<label for=\"book-search\">搜索全书</label><input id=\"book-search\" type=\"search\">"
                "<p id=\"book-count\" role=\"status\"></p><nav id=\"book-toc\" aria-label=\"章节目录\">"
                "<!-- STATIC_TOC --></nav></main><script src=\"chapters.js\" defer></script>"
                "<script src=\"reader.js\" defer></script></body></html>")
 (build-path (publication-root) "template.html"))
