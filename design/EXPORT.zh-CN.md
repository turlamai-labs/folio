# 整书导出

可选的导出工具按章节顺序读取已构建的 Folio 站点，保留渲染后的正文、表格和代码，
并把跨章节链接和锚点转换为书内链接。书站工具栏和反馈控件不进入导出文件。
工具会嵌入本地图片，远程图片请在导出前纳入书籍资产。

导出工具是 Folio 的一部分，用 Racket 实现，不依赖 Node.js。PDF 由本机已安装的
Chromium 系浏览器（Chrome、Edge 或 Chromium）打印，`scripts/install` 会装好驱动它的
`cdp` 包；找不到浏览器时可用 `CDP_BROWSER` 指定可执行文件。

EPUB 需要 Pandoc 3.8.3。若终端找不到 Pandoc，可用 `FOLIO_PANDOC` 指定可执行文件。
导出中文 PDF 时，系统需要安装中文字体。

在书籍仓构建站点并导出：

```sh
raco folio build
raco folio --format pdf --destination book.pdf export
raco folio --format epub --destination book.epub export
```

如果书站产物不在 `dist/`，用 `--output <站点目录>` 指定来源。已存在的导出文件不会被覆盖。
PDF 使用 A4 页面和可点击的目录。EPUB 3 采用可重排章节和 Pandoc 生成的导航。
分页、字体和 SVG 呈现因环境和阅读器而异，发布前请复核版式、图片、链接和阅读顺序。
