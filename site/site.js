(() => {
  const root = document.documentElement;
  const links = document.querySelectorAll('[data-docs]');
  const updateLinks = () => {
    const documentName = root.lang.toLowerCase().startsWith('zh') ? 'README.zh-CN.md' : 'README.md';
    for (const link of links) link.href = new URL(documentName, 'https://github.com/turlamai-labs/folio/blob/main/');
  };
  new MutationObserver(updateLinks).observe(root, { attributes: true, attributeFilter: ['lang'] });
  updateLinks();
})();
