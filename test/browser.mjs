import assert from 'node:assert/strict';
import { mkdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { chromium } from 'playwright';
import { serveDirectory } from '../tools/static-server.mjs';

const [source, configFile, screenshotDirectory = 'visual-review'] = process.argv.slice(2);
if (!source || !configFile) throw new Error('Usage: scripts/browser-test SITE_DIR TEST_CONFIG [SCREENSHOT_DIR]');
const config = JSON.parse(await readFile(configFile, 'utf8'));
const server = await serveDirectory(source);
const { base } = server;
let browser;

function fencedBlocks(sourceText) {
  const blocks = [];
  let fence;
  let lines;
  for (const line of sourceText.replace(/\r\n/g, '\n').split('\n')) {
    if (!fence) {
      const open = line.match(/^ {0,3}(`{3,}|~{3,})(.*)$/);
      if (open) { fence = open[1]; lines = []; }
    } else {
      const close = line.match(/^ {0,3}(`{3,}|~{3,})[ \t]*$/);
      if (close && close[1][0] === fence[0] && close[1].length >= fence.length) {
        blocks.push(lines.join('\n'));
        fence = undefined;
      } else {
        lines.push(line);
      }
    }
  }
  assert.equal(fence, undefined, 'Unclosed source code fence');
  return blocks;
}

try {
  browser = await chromium.launch({
    headless: true,
    ...(process.env.FOLIO_CHROMIUM_CHANNEL ? { channel: process.env.FOLIO_CHROMIUM_CHANNEL } : {}),
  });
  const staticPage = await browser.newPage({ javaScriptEnabled: false });
  await staticPage.goto(base.href);
  assert.equal(await staticPage.locator('#book-toc a').count(), config.chapters);
  // Detect the shared renderer, rather than hard-coding the quickstart's tree.
  // Flat directory books remain supported without a new configuration field.
  const grouped = await staticPage.locator('#book-toc > .folio-directory-tree').count() === 1;
  if (config.groupedDirectory) assert.ok(grouped, 'Expected grouped homepage directory');
  const staticUrls = await staticPage.locator('#book-toc a').evaluateAll(links => links.map(link => link.href));
  assert.equal(new Set(staticUrls).size, config.chapters, 'Duplicate static directory URL');
  if (grouped) {
    const groups = await staticPage.locator('#book-toc details').all();
    assert.ok(groups.length > 0, 'Empty grouped directory');
    assert.equal(await staticPage.locator('#book-toc details[open]').count(), 0,
      'Groups must start collapsed');
    const hiddenLink = staticPage.locator('#book-toc details a').first();
    assert.equal(await hiddenLink.isVisible(), false);
    // DOM preorder opens parents before children; reverse order closes children
    // before parents, including arbitrary-depth trees with multiple siblings.
    for (const [index, group] of groups.entries()) {
      const summary = group.locator(':scope > summary');
      assert.equal(await summary.count(), 1);
      assert.ok((await summary.textContent()).trim(), 'Empty group label');
      assert.ok(await summary.isVisible(), 'Group parent was not opened');
      await summary.focus();
      await staticPage.keyboard.press(index % 2 ? 'Space' : 'Enter');
      assert.equal(await group.getAttribute('open'), '', 'Keyboard did not open group');
    }
    const visible = await staticPage.locator('#book-toc a:visible').count();
    assert.equal(visible, config.chapters, 'Expanded directory hides chapter links');
    for (const width of [390, 900, 1440]) {
      await staticPage.setViewportSize({ width, height: 900 });
      assert.ok(await staticPage.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
        'Expanded homepage directory overflows at ' + width + 'px');
    }
    for (const group of groups.slice().reverse()) {
      const summary = group.locator(':scope > summary');
      await summary.focus();
      await staticPage.keyboard.press('Space');
      assert.equal(await group.getAttribute('open'), null, 'Keyboard did not close group');
    }
    assert.equal(await hiddenLink.isVisible(), false, 'Collapsed group exposes a chapter link');
    // Reopen the ancestors of a real chapter, then use the actual link.
    for (const group of await hiddenLink.locator('xpath=ancestor::details').all()) {
      await group.locator(':scope > summary').click();
    }
    assert.ok(await hiddenLink.isVisible());
    const href = await hiddenLink.getAttribute('href');
    await hiddenLink.click();
    assert.equal(staticPage.url(), new URL(href, base).href);
    assert.equal(await staticPage.locator('main h1').count(), 1);
    await staticPage.goto(base.href);
    const first = staticPage.locator('#book-toc a').first();
    for (const group of await first.locator('xpath=ancestor::details').all()) {
      await group.locator(':scope > summary').click();
    }
    console.log('Grouped directory passed keyboard and expanded-layout checks for ' + groups.length + ' groups.');
  }
  await staticPage.locator('#book-toc a').first().click();
  assert.equal(await staticPage.locator('main h1').count(), 1);
  await staticPage.close();

  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write']);
  if (config.legacyResume) {
    await page.addInitScript(url => {
      if (!sessionStorage.getItem('legacy-test')) {
        localStorage.setItem('atb:last', JSON.stringify({ url }));
        localStorage.setItem('atb:fs', '2');
        sessionStorage.setItem('legacy-test', 'yes');
      }
    }, config.legacyResume.from);
  }

  await page.goto(base.href);
  if (config.legacyResume) {
    assert.equal(await page.locator('#book-resume').getAttribute('href'), config.legacyResume.to);
    assert.equal(await page.locator('html').getAttribute('data-size'), 'large');
  }
  const chapters = await page.evaluate(() => window.BOOK_CHAPTERS);
  assert.deepEqual(staticUrls.slice().sort(),
    chapters.map(entry => new URL(entry.url, base).href).sort(),
    'Static directory differs from the chapter index');
  const route = chapters[1];
  const passage = route.passages.find(p => p.id.startsWith('folio-passage-') && p.text.length > 30);
  assert.ok(passage, 'Expected a searchable paragraph');
  const query = passage.text.slice(0, 16).trim();
  const searchTrigger = page.getByRole('button', { name: '搜索全书', exact: true });
  assert.equal(await searchTrigger.locator('kbd').textContent(),
    process.platform === 'darwin' ? '⌘ K' : 'Ctrl K');
  await searchTrigger.click();
  assert.equal(await page.locator('#book-search:focus').count(), 1);
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.activeElement.matches('.reader-search-trigger'));
  await searchTrigger.click();
  await page.locator('#book-search').fill(query);
  assert.equal(await page.locator('#book-toc a').count(), config.chapters, 'Search must leave the directory intact');
  const resultUrl = new URL(route.url + '#' + passage.id, base);
  const result = page.locator('.reader-results a').filter({ has: page.locator('mark') });
  const resultHrefs = await result.evaluateAll(nodes => nodes.map(node => node.href));
  assert.ok(resultHrefs.includes(resultUrl.href), 'Search result must link to the indexed passage');
  await page.keyboard.press('ArrowDown');
  assert.equal(await page.locator('.reader-results a:focus').count(), 1);
  await page.locator('.reader-results a').evaluateAll((nodes, url) => nodes.find(node => node.href === url).focus(), resultUrl.href);
  await page.keyboard.press('Enter');
  await page.waitForURL(resultUrl.href);
  await page.waitForFunction(id => document.activeElement.id === id, passage.id);
  assert.ok(await page.locator('main :target').isVisible());
  assert.ok(await page.locator('main :target').evaluate(el => el.getBoundingClientRect().top >= 60));
  assert.equal(await page.locator('#book-toc [aria-current="page"]').count(), 1);

  await page.keyboard.press('Control+k');
  await page.locator('#book-search').fill(query);
  await page.keyboard.press('Escape');
  await page.locator('.reader-search-dialog[open]').waitFor({ state: 'hidden' });
  await page.waitForFunction(id => document.activeElement.id === id, passage.id);
  assert.ok(await page.locator('.reader-sidebar').isVisible());
  assert.ok(await page.locator('.reader-outline').isVisible());
  const settings = page.locator('.reader-preferences-trigger');
  const preferences = page.locator('.reader-preferences');
  const theme = preferences.locator('select').first();
  const size = preferences.locator('select').nth(1);
  await settings.click();
  await theme.selectOption('dark');
  await size.selectOption('large');
  await preferences.locator('.reader-focus').click();
  assert.equal(await page.locator('.reader-sidebar').isVisible(), false);
  await preferences.locator('.reader-focus').click();
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.activeElement.classList.contains('reader-preferences-trigger'));
  await page.reload();
  assert.equal(await page.locator('html').getAttribute('data-theme'), 'dark');
  assert.equal(await page.locator('html').getAttribute('data-size'), 'large');
  await page.setViewportSize({ width: 900, height: 850 });
  assert.ok(await page.locator('.reader-sidebar').isVisible());
  assert.equal(await page.locator('.reader-outline').isVisible(), false);
  await page.setViewportSize({ width: 390, height: 844 });
  assert.equal(await page.locator('.reader-sidebar').isVisible(), false);
  await page.locator('.reader-menu').click();
  assert.ok(await page.locator('.reader-drawer[open] #book-toc').isVisible());
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.activeElement.classList.contains('reader-menu'));
  assert.equal(await page.locator('.reader-sidebar').isVisible(), false);

  await page.goto(base.href);
  assert.equal(await page.locator('#book-resume').getAttribute('href'), route.url);
  if (config.editLink) {
    await page.locator('#book-toc a').first().click();
    assert.equal(await page.locator('.book-feedback a').nth(1).getAttribute('href'), config.editLink);
  }
  if (config.volume) {
    await page.goto(new URL(config.volume, base).href);
    assert.ok(await page.locator('main ol a').count() > 0);
  }
  const bookConfig = await page.evaluate(() => window.BOOK_CONFIG);
  // Redirects declared in the manifest reach the reader through the index;
  // a test configuration may list further routes.
  for (const [from, to] of Object.entries({ ...(bookConfig.redirects || {}), ...(config.redirects || {}) })) {
    await page.goto(new URL(from, base).href);
    await page.waitForURL(new URL(to, base).href);
  }

  const sample = '#lang racket\n; comment\n(define x "a; b")\n(+ x 42)\n';
  const fixture = new URL('__reader_fixture', base).href;
  await page.route(fixture, route => route.fulfill({
    contentType: 'text/html',
    body: '<main><pre><code class="language-racket"></code></pre></main><script>window.BOOK_CHAPTERS=[];document.querySelector("code").textContent=' +
      JSON.stringify(sample) + ';</script><script src="/reader.js"></script>',
  }));
  await page.goto(fixture);
  for (const kind of ['comment', 'keyword', 'string', 'literal']) {
    assert.ok(await page.locator('pre code .syntax-' + kind).count() > 0, 'Missing ' + kind + ' highlight');
  }
  await page.locator('.copy-code').click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), sample);

  const failures = [];
  const normalize = text => text.replace(/\r\n/g, '\n').replace(/\n$/, '');
  for (const chapter of chapters) {
    const response = await page.goto(new URL(chapter.url, base).href);
    if (!response?.ok()) failures.push(chapter.slug + ': HTTP ' + response?.status());
    const brokenImages = await page.locator('main img').evaluateAll(async images => {
      await Promise.all(images.map(img => img.decode().catch(() => {})));
      return images.filter(img => !img.complete || img.naturalWidth === 0).map(img => img.getAttribute('src'));
    });
    if (brokenImages.length) failures.push(chapter.slug + ': broken images ' + brokenImages.join(', '));
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) {
      failures.push(chapter.slug + ': horizontal page overflow at mobile width');
    }
    if (config.codeFidelity) {
      const actual = (await page.locator('main pre code').allTextContents()).map(normalize);
      const expected = fencedBlocks(chapter.text).map(normalize);
      if (JSON.stringify(actual) !== JSON.stringify(expected)) failures.push(chapter.slug + ': rendered code differs from source');
    }
  }
  assert.deepEqual(failures, []);
  await mkdir(screenshotDirectory, { recursive: true });
  const capture = name => page.screenshot({ path: resolve(screenshotDirectory, name + '.png'), animations: 'disabled' });
  for (const [width, height] of [[1440, 900], [900, 850], [390, 844]]) {
    await page.setViewportSize({ width, height });
    for (const color of ['light', 'dark']) {
      for (const [label, url] of [['home', ''], ['chapter', route.url]]) {
        await page.goto(new URL(url, base).href);
        await page.evaluate(() => window.scrollTo(0, 0));
        await settings.click();
        await theme.selectOption(color);
        await size.selectOption('normal');
        if (label === 'chapter') await capture('settings-' + width + '-' + color);
        await page.keyboard.press('Escape');
        await page.evaluate(async () => {
          await document.fonts.ready;
          document.activeElement.blur();
          window.scrollTo(0, 0);
        });
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
        assert.equal(await searchTrigger.locator('.reader-search-icon').isVisible(), true);
        assert.equal(await searchTrigger.locator('.reader-search-label').isVisible(), width > 760);
        assert.equal(await searchTrigger.locator('kbd').isVisible(), width > 760);
        const triggerBox = await searchTrigger.boundingBox();
        assert.ok(triggerBox.height >= 44 && triggerBox.width >= (width > 760 ? 176 : 44));
        await capture(label + '-' + width + '-' + color);
        if (grouped && label === 'home') {
          const summaries = await page.locator('#book-toc details > summary').all();
          for (const summary of summaries) await summary.click();
          assert.equal(await page.locator('#book-toc a:visible').count(), config.chapters);
          assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
          await page.evaluate(() => window.scrollTo(0, 0));
          await capture('home-expanded-' + width + '-' + color);
        }
      }
      if (width === 390) {
        await page.locator('.reader-menu').click();
        await capture('directory-' + color);
        await page.keyboard.press('Escape');
        await page.locator('.reader-search-trigger').click();
        await page.locator('#book-search').fill(query);
        await capture('search-' + color);
        await page.keyboard.press('Escape');
      }
    }
  }
  assert.deepEqual(errors, []);
  console.log('Browser checks passed for ' + chapters.length + ' chapters.');
} finally {
  await browser?.close();
  server.close();
}
