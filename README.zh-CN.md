# Folio

[English](README.md) · **简体中文**

Folio 把技术手稿构建为静态书站。Racket 和 Pollen 负责渲染章节，HTML、CSS 和原生
JavaScript 阅读器提供目录、段落搜索、阅读设置和代码复制。

## 试用

安装 **Racket 9.3** 完整发行版，确保终端能运行 `racket` 和 `raco`。在仓库目录执行：

```sh
scripts/install
raco folio --manifest examples/quickstart/folio.rktd build
raco folio --manifest examples/quickstart/folio.rktd check
python3 -m http.server 8765 --directory dist
```

Windows 下把第一行换成 `racket scripts/install.rkt`。
打开 `http://127.0.0.1:8765/` 试读两章中文示例。安装脚本使用仓库锁定的包目录，并校验
实际安装的提交。已有 Racket 环境如有包冲突，请为安装与使用设置同一个新的绝对路径
`PLTUSERHOME`。通过 `--output` 可指定尚未创建的输出目录。构建失败时，该路径不会留下半成品。

## 出版一本书

以[示例配置](examples/quickstart/folio.rktd)和[预处理模块](examples/quickstart/stage.rkt)为起点。
配置中的 `stage` 模块把 Pollen 源写到 `(publication-root)`，再调用 `write-chapter-index`
记录书籍元信息和章节。构建会渲染章节、为给定版本的正文建立段落锚点、核验结果并产出可部署到
静态托管的目录。可以在配置中声明公共资产与书籍专用检查。首页分组目录（`directory`）、
旧地址跳转页（`redirects`）和旧标题锚点（`anchors`）由 Folio 统一生成并校验；章节路径和
内容规则仍由各书维护。原有平铺目录仍受支持。

`raco folio --destination links.json --site https://example.org/ links` 输出已构建书站的外链清单（站点默认取书站的 CNAME），
对 `--check-host` 指定的每个域名逐条给出参考性的联网结果。

三本书都在 CI 中使用完整 Git 提交锁定 Folio。[共享构建动作](.github/actions/build-book/action.yml)
会构建两次、比较生成结果，并在 Chromium 中验证阅读器。每次推送 `main` 都会为组织里的每本书开一个
更新锁定提交的 pull request；该流程需要 `FOLIO_SYNC_TOKEN` secret。API 与配置见[架构文档](design/ARCHITECTURE.md)。

## 阅读器与无障碍

[阅读设计契约](design/DESIGN.md)说明桌面、平板和手机布局。按 Ctrl/⌘+K 或斜杠可打开搜索。
阅读设置与进度按书保存在当前浏览器。关闭 JavaScript 后，章节、首页目录和段落链接仍可阅读。
阅读器界面目前为中文。

## 状态与反馈

Folio 已收录在 [Racket Package Catalog](https://pkgs.racket-lang.org/package/folio)。需要可复现构建时，请使用固定的 Git 提交与锁定文件。阅读器包含单章打印样式，也提供
[整书 PDF 与 EPUB 导出预览](design/EXPORT.zh-CN.md)。请通过本仓 Issues 反馈问题或建议。Folio 使用 [MIT 许可证](LICENSE)。
