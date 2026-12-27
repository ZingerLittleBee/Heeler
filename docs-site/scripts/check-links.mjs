#!/usr/bin/env node
// Checks the static build in dist/ (run after `pnpm run build`):
//
// - every internal href/src resolves to an emitted file or page, and every
//   #fragment exists as an id on the target page;
// - the emitted pages are exactly the index plus the guides in src/guides.json
//   in both English and Chinese, so unpublished docs never ship;
// - each guide's Markdown (/<slug>.md and /zh/<slug>.md, for the page actions)
//   exists, and no other Markdown ships;
// - the 404 page and both search indexes (/api/search.json, /zh/api/search.json) exist.
//
// Node built-ins only. Exits 1 and lists every failure with its source page.

import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { dirname, join, relative, resolve as resolvePath, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const dist = join(root, 'dist');
const failures = [];

if (!existsSync(dist)) {
  console.error('dist/ is missing; run `pnpm run build` first.');
  process.exit(1);
}

/** @param {string} dir @returns {string[]} */
function walk(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    return entry.isDirectory() ? walk(path) : [path];
  });
}

/** @param {string} value */
function decodeEntities(value) {
  return value
    .replace(/&#x([0-9a-f]+);/gi, (_, hex) => String.fromCodePoint(Number.parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(Number(dec)))
    .replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');
}

/**
 * Site route of an emitted HTML file: dist/tailscale.html -> /tailscale, dist/index.html -> /.
 * @param {string} file
 */
function routeOf(file) {
  const path = relative(dist, file).split(sep).join('/').replace(/\.html$/, '');
  return path === 'index' ? '/' : `/${path.replace(/\/index$/, '')}`;
}

const htmlFiles = walk(dist).filter((file) => file.endsWith('.html'));
/** @type {Map<string, { file: string, ids: Set<string>, html: string }>} */
const pages = new Map();
for (const file of htmlFiles) {
  const html = readFileSync(file, 'utf8');
  const ids = new Set([...html.matchAll(/\sid="([^"]*)"/g)].map((match) => decodeEntities(match[1])));
  pages.set(routeOf(file), { file, ids, html });
}

/**
 * Resolves an internal path to a page route, or `asset` for a non-HTML file.
 * `/tailscale.html` and `/guide/index.html` map to their pages (Workers
 * redirects them there), so their fragments are checked too.
 * @param {string} path decoded path
 * @returns {string | undefined}
 */
function resolve(path) {
  const trimmed = path.length > 1 ? path.replace(/\/$/, '') : path;
  const route = trimmed.replace(/(\/index)?\.html$/, '') || '/';
  if (pages.has(route)) return route;
  const file = join(dist, path);
  if (existsSync(file) && statSync(file).isFile()) return 'asset';
  return undefined;
}

/**
 * URLs referenced by a page: href and src values plus each srcset candidate.
 * @param {string} html
 */
function referencesOf(html) {
  return [...html.matchAll(/\s(href|src|srcset)="([^"]*)"/g)].flatMap((match) => {
    const value = decodeEntities(match[2] ?? '');
    if (match[1] !== 'srcset') return [value];
    return value.split(',').map((candidate) => candidate.trim().split(/\s+/)[0] ?? '');
  });
}

/**
 * Plain visible text of an HTML fragment (tags stripped, entities decoded, whitespace normalized).
 * @param {string} fragment
 */
function textOf(fragment) {
  return decodeEntities(fragment.replace(/<[^>]*>/g, '')).replace(/\s+/g, ' ').trim();
}

/**
 * Reads an exact HTML attribute value from a tag's attribute string, requiring
 * start-of-string or whitespace before the name so prefixed attributes like
 * `data-href` never match `href`.
 * @param {string} attrs
 * @param {string} name
 */
function getAttr(attrs, name) {
  const match = attrs.match(new RegExp(`(?:^|\\s)${name}="([^"]*)"`, 'i'));
  return match ? decodeEntities(match[1] ?? '') : undefined;
}

/**
 * Checks that the guide's footer container (the container holding the Edit on GitHub link)
 * contains a single <a> element with both the App Store href and the exact localized label.
 * @param {string} html
 * @param {boolean} isZhRoute
 */
function hasGuideFooterAppStoreLink(html, isZhRoute) {
  const expectedEditLabel = isZhRoute ? '在 GitHub 上编辑' : 'Edit on GitHub';
  const expectedAppStoreLabel = isZhRoute ? '在 App Store 下载 Heeler' : 'Download Heeler on the App Store';
  const appStoreHref = 'https://apps.apple.com/app/id6797263135';
  const leafDivs = html.matchAll(/<div\b[^>]*>((?:(?!<\/?div\b)[\s\S])*)<\/div>/gi);

  for (const [, inner = ''] of leafDivs) {
    const anchors = [...inner.matchAll(/<a\b([^>]*)>([\s\S]*?)<\/a>/gi)].map(([, attrs = '', body = '']) => ({
      href: getAttr(attrs, 'href') ?? '',
      text: textOf(body),
    }));
    const hasEditLink = anchors.some(
      (anchor) => anchor.href.startsWith('https://github.com/ZingerLittleBee/Heeler/blob/') && anchor.text === expectedEditLabel,
    );
    if (!hasEditLink) continue;

    return anchors.some((anchor) => anchor.href === appStoreHref && anchor.text === expectedAppStoreLabel);
  }
  return false;
}

// 1. Internal links and fragments.
for (const [route, page] of pages) {
  for (const ref of referencesOf(page.html)) {
    if (ref === '' || /^[a-z][a-z0-9+.-]*:/i.test(ref) || ref.startsWith('//')) continue;
    if (!ref.startsWith('/') && !ref.startsWith('#')) {
      failures.push(`${route}: relative link "${ref}" (guides must link through the site or GitHub)`);
      continue;
    }

    const hashIndex = ref.indexOf('#');
    let path;
    let fragment;
    try {
      path = decodeURIComponent((hashIndex === -1 ? ref : ref.slice(0, hashIndex)).split('?')[0] ?? '');
      fragment = hashIndex === -1 ? '' : decodeURIComponent(ref.slice(hashIndex + 1));
    } catch {
      failures.push(`${route}: malformed URL "${ref}"`);
      continue;
    }
    const target = path === '' ? route : resolve(path);

    if (target === undefined) {
      failures.push(`${route}: "${ref}" does not resolve to an emitted page or file`);
    } else if (fragment !== '' && target !== 'asset' && !pages.get(target)?.ids.has(fragment)) {
      failures.push(`${route}: "${ref}" has no element with id "${fragment}" on ${target}`);
    }
  }
}

// 2. Published routes: exactly the index plus the configured guides in English and Chinese.
const config = JSON.parse(readFileSync(join(root, 'src', 'guides.json'), 'utf8'));
/** @type {string[]} */
const guides = config.sections.flatMap((/** @type {{ guides: string[] }} */ section) => section.guides);
const expected = new Set([
  '/',
  '/zh',
  '/404',
  ...guides.map((slug) => `/${slug}`),
  ...guides.map((slug) => `/zh/${slug}`),
]);
for (const route of expected) {
  if (!pages.has(route)) failures.push(`missing page ${route}`);
}
for (const route of pages.keys()) {
  if (!expected.has(route)) failures.push(`unexpected page ${route} (not listed in src/guides.json)`);
}
for (const route of [
  '/releasing',
  '/native-windows-testing',
  '/herdr-core-testing',
  '/adhoc-install',
  '/zh/releasing',
  '/zh/native-windows-testing',
  '/zh/herdr-core-testing',
  '/zh/adhoc-install',
]) {
  if (resolve(route) !== undefined) failures.push(`${route} must not be published`);
}
if (!existsSync(join(dist, 'api', 'search.json'))) failures.push('missing search index /api/search.json');
if (!existsSync(join(dist, 'zh', 'api', 'search.json'))) failures.push('missing search index /zh/api/search.json');

// 3. Guide Markdown for "Copy Markdown" and "Open" (src/pages/[...slug].md.ts).
const markdownFiles = new Set(
  walk(dist)
    .filter((file) => file.endsWith('.md'))
    .map((file) => relative(dist, file).split(sep).join('/')),
);
const expectedMarkdown = new Set([
  ...guides.map((slug) => `${slug}.md`),
  ...guides.map((slug) => `zh/${slug}.md`),
]);
for (const file of expectedMarkdown) {
  if (!markdownFiles.has(file)) failures.push(`missing Markdown /${file}`);
}
for (const file of markdownFiles) {
  if (!expectedMarkdown.has(file)) failures.push(`unexpected Markdown /${file} (not a published guide)`);
}

// 4. Canonical/indexing contracts and reciprocal language alternatives.
const origin = 'https://docs.heelerapp.com';
const sitemap = readFileSync(join(dist, 'sitemap-0.xml'), 'utf8');
const sitemapURLs = [...sitemap.matchAll(/<loc>(.*?)<\/loc>/g)].map((match) => match[1]);
const indexable = [...expected].filter((route) => route !== '/404').map((route) => `${origin}${route}`);
const redirects = new Set(readFileSync(join(dist, '_redirects'), 'utf8').trim().split('\n'));
if (!existsSync(join(dist, 'social-card.jpg'))) failures.push('missing social sharing image');
if (redirects.size !== indexable.length * 4 - 1 || !redirects.has('/sitemap.xml /sitemap-index.xml 301')) {
  failures.push('redirects must cover only published indexable page aliases and /sitemap.xml');
}
for (const prefix of ['', 'zh/']) {
  const index = join(dist, prefix, 'llms.txt');
  const full = join(dist, prefix, 'llms-full.txt');
  if (!existsSync(index)) failures.push(`missing /${prefix}llms.txt`);
  if (!existsSync(full)) failures.push(`missing /${prefix}llms-full.txt`);
  const listed = existsSync(index)
    ? [...readFileSync(index, 'utf8').matchAll(/^- \[.*?\]\((\S+?\.md)\)/gm)].map((match) => match[1])
    : [];
  if (JSON.stringify(listed) !== JSON.stringify(guides.map((slug) => `${origin}/${prefix}${slug}.md`))) {
    failures.push(`/${prefix}llms.txt must link every guide's Markdown in sidebar order`);
  }
  const sources = existsSync(full) ? [...readFileSync(full, 'utf8').matchAll(/^Source: (\S+)$/gm)].map((match) => match[1]) : [];
  if (JSON.stringify(sources) !== JSON.stringify(guides.map((slug) => `${origin}/${prefix}${slug}`))) {
    failures.push(`/${prefix}llms-full.txt must hold every guide in sidebar order`);
  }
}
if (JSON.stringify([...sitemapURLs].sort()) !== JSON.stringify(indexable.sort())) {
  failures.push('sitemap must contain exactly the clean canonical URLs, without 404 or non-HTML endpoints');
}
for (const [route, { html }] of pages) {
  const canonical = [...html.matchAll(/<link rel="canonical" href="([^"]+)"/g)].map((match) => match[1]);
  const noindex = /name="robots" content="noindex"/.test(html);
  if (route === '/404') {
    if (!noindex || canonical.length || html.includes('application/ld+json')) failures.push('/404: must be noindex without canonical or structured data');
    continue;
  }
  if (noindex || canonical.length !== 1 || canonical[0] !== `${origin}${route}`) failures.push(`${route}: incorrect canonical or indexing directive`);
  if (!html.includes('name="apple-itunes-app" content="app-id=6797263135"')) failures.push(`${route}: missing Smart App Banner`);
  for (const metadata of [
    `property="og:image" content="${origin}/social-card.jpg"`,
    'property="og:image:width" content="1200"',
    'property="og:image:height" content="630"',
    'name="twitter:card" content="summary_large_image"',
    `name="twitter:image" content="${origin}/social-card.jpg"`,
  ]) {
    if (!html.includes(metadata)) failures.push(`${route}: missing social metadata ${metadata}`);
  }
  const aliases = route === '/'
    ? ['/index', '/index.html']
    : [`${route}.html`, `${route}/`, `${route}/index`, `${route}/index.html`];
  for (const alias of aliases) {
    if (!redirects.has(`${alias} ${route} 301`)) failures.push(`${alias}: missing permanent redirect to ${route}`);
  }
  const en = route === '/zh' ? '/' : route.replace(/^\/zh\//, '/');
  const zh = en === '/' ? '/zh' : `/zh${en}`;
  for (const [lang, target] of [['en', en], ['zh-Hans', zh], ['x-default', en]]) {
    if (!html.includes(`hreflang="${lang}" href="${origin}${target}"`)) failures.push(`${route}: incorrect ${lang} alternate`);
  }
  const sitemapEntry = [...sitemap.matchAll(/<url>(.*?)<\/url>/g)].find((match) => match[1].includes(`<loc>${origin}${route}</loc>`))?.[1] ?? '';
  for (const [lang, target] of [['en', en], ['zh-Hans', zh]]) {
    if (!sitemapEntry.includes(`hreflang="${lang}" href="${origin}${target}"`)) failures.push(`${route}: incorrect ${lang} sitemap alternate`);
  }
  const markdownAlternates = [...html.matchAll(/<link\b([^>]*)>/gi)]
    .map(([, attrs = '']) => attrs)
    .filter((attrs) => getAttr(attrs, 'rel') === 'alternate' && getAttr(attrs, 'type') === 'text/markdown')
    .map((attrs) => getAttr(attrs, 'href'));
  const expectedAlternates = route === '/' || route === '/zh' ? [] : [`${origin}${route}.md`];
  if (JSON.stringify(markdownAlternates) !== JSON.stringify(expectedAlternates)) failures.push(`${route}: incorrect text/markdown alternate`);
  const graph = JSON.parse(html.match(/<script[^>]*type="application\/ld\+json"[^>]*>(.*?)<\/script>/s)?.[1] ?? '{}')['@graph'] ?? [];
  if (route !== '/' && route !== '/zh') {
    const article = graph.find((item) => item['@type'] === 'TechArticle');
    const breadcrumb = graph.find((item) => item['@type'] === 'BreadcrumbList');
    if (article?.url !== `${origin}${route}` || breadcrumb?.itemListElement?.[1]?.item !== article?.url) failures.push(`${route}: incorrect article/breadcrumb data`);
  }
  for (const [tag] of html.matchAll(/<img\b[^>]*src="\/images\/[^>]*>/g)) {
    if (!/\sheight="\d+"/.test(tag) || !tag.includes('loading="lazy"')) failures.push(`${route}: screenshot needs height and lazy loading`);
  }

  // Server-rendered same-page cross-locale <a> link in raw HTML.
  const isZhRoute = route === '/zh' || route.startsWith('/zh/');
  const altTarget = isZhRoute ? en : zh;
  const altLang = isZhRoute ? 'en' : 'zh-Hans';
  const hasCrossLocaleLink = [...html.matchAll(/<a\b([^>]*)>/gi)].some(([, attrs = '']) =>
    getAttr(attrs, 'href') === altTarget && getAttr(attrs, 'hreflang')?.toLowerCase() === altLang.toLowerCase(),
  );
  if (!hasCrossLocaleLink) {
    failures.push(`${route}: missing server-rendered cross-locale <a href="${altTarget}" hreflang="${altLang}">`);
  }

  // Guide footer App Store download link (single <a> in the footer container holding Edit on GitHub).
  if (route !== '/' && route !== '/zh') {
    const expectedLabel = isZhRoute ? '在 App Store 下载 Heeler' : 'Download Heeler on the App Store';
    if (!hasGuideFooterAppStoreLink(html, isZhRoute)) {
      failures.push(`${route}: missing localized guide footer App Store link (${expectedLabel})`);
    }
  }
}

// 5. Configured SEO overrides (src/guides.json) are reflected in raw HTML.
for (const [locale, overrides] of Object.entries(config.seo ?? {})) {
  for (const [slug, { seoTitle, seoDescription }] of Object.entries(overrides)) {
    const route = slug === 'index'
      ? (locale === 'zh' ? '/zh' : '/')
      : (locale === 'zh' ? `/zh/${slug}` : `/${slug}`);
    const page = pages.get(route);
    if (!page) {
      failures.push(`seo.${locale}.${slug}: route ${route} does not exist`);
      continue;
    }
    const titleMatch = page.html.match(/<title>(.*?)<\/title>/s);
    const actualTitle = titleMatch ? decodeEntities(titleMatch[1]) : '';
    if (seoTitle && !actualTitle.includes(seoTitle)) {
      failures.push(`${route}: <title> "${actualTitle}" does not include seoTitle "${seoTitle}"`);
    }
    const descMatch = page.html.match(/<meta\s+name="description"\s+content="([^"]*)"/);
    const actualDesc = descMatch ? decodeEntities(descMatch[1]) : '';
    if (seoDescription && actualDesc !== seoDescription) {
      failures.push(`${route}: <meta name="description"> "${actualDesc}" does not match seoDescription "${seoDescription}"`);
    }
  }
}

// 6. In-app deep-link anchors referenced by HeelerTests (CodexLaunchTests.swift).
for (const route of ['/chat-troubleshooting', '/zh/chat-troubleshooting']) {
  for (const anchor of ['codex-started-without---no-daemon', 'cant-tell-the-conversation']) {
    if (!pages.get(route)?.ids.has(anchor)) {
      failures.push(`${route}: missing required app deep-link anchor #${anchor}`);
    }
  }
}

const repoRoot = resolvePath(root, '..');
const markdownLinkPattern = /\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)/g;
const htmlRefPattern = /\b(?:href|src)=["']([^"']+)["']/gi;
const guidesSourceFiles = [
  ...guides.map((slug) => join(repoRoot, 'docs', 'guides', `${slug}.md`)),
  ...guides.map((slug) => join(repoRoot, 'docs', 'guides', 'zh', `${slug}.md`)),
];
for (const sourceFile of guidesSourceFiles) {
  if (!existsSync(sourceFile)) {
    failures.push(`${relative(repoRoot, sourceFile)}: missing source guide file`);
    continue;
  }
  const sourceText = readFileSync(sourceFile, 'utf8');
  const sourceDir = dirname(sourceFile);
  const refs = [
    ...[...sourceText.matchAll(markdownLinkPattern)].map((match) => match[1] ?? ''),
    ...[...sourceText.matchAll(htmlRefPattern)].map((match) => match[1] ?? ''),
  ];
  for (const ref of refs) {
    if (ref === '' || ref.startsWith('#') || ref.startsWith('//') || /^[a-z][a-z0-9+.-]*:/i.test(ref)) continue;
    const rawTarget = (ref.split('#')[0] ?? '').split('?')[0] ?? '';
    if (rawTarget === '') continue;
    let decodedTarget;
    try {
      decodedTarget = decodeURIComponent(rawTarget);
    } catch {
      failures.push(`${relative(repoRoot, sourceFile)}: malformed relative link "${ref}"`);
      continue;
    }
    const diskTarget = decodedTarget.startsWith('/')
      ? resolvePath(repoRoot, decodedTarget.slice(1))
      : resolvePath(sourceDir, decodedTarget);
    if (!existsSync(diskTarget)) {
      failures.push(`${relative(repoRoot, sourceFile)}: broken repo-relative link "${ref}"`);
    }
  }
}

if (failures.length > 0) {
  console.error(`check-links: ${failures.length} problem(s)\n`);
  for (const failure of failures) console.error(`  ${failure}`);
  process.exit(1);
}
console.log(`check-links: ${pages.size} pages and ${markdownFiles.size} guide Markdown files; links, fragments, metadata, and ${sitemapURLs.length} bilingual sitemap URLs passed.`);
