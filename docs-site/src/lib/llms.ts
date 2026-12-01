import { statSync } from 'node:fs';
import { join } from 'node:path';
import { guideSections, guidesDir, type Locale } from './guides.ts';
import { toRawMarkdown } from './raw-markdown.ts';
import { source } from './source.ts';

export type GuidePage = NonNullable<ReturnType<typeof source.getPage>>;

export interface LlmsLink {
  title: string;
  url: string;
  description: string;
}

export interface LlmsCopy {
  title: string;
  summary: string;
  details: string;
  optional: readonly LlmsLink[];
}

const repoRoot = import.meta.env.HEELER_REPO_ROOT;

function isDirectory(repoPath: string): boolean {
  try {
    return statSync(join(repoRoot, repoPath)).isDirectory();
  } catch {
    return false;
  }
}

function siteOf(site: URL | undefined): URL {
  if (site === undefined) throw new Error('astro.config.mjs must set `site` for absolute links');
  return site;
}

export function guideMarkdown(page: GuidePage, site: URL | undefined): string {
  return toRawMarkdown(page.data.entry.body ?? '', {
    sourcePath: `${guidesDir}/${page.path}`,
    site: siteOf(site).href,
    isDirectory,
  });
}

function guidePage(slug: string, locale: Locale): GuidePage {
  const page = source.getPage([slug], locale);
  if (page === undefined) throw new Error(`There is no ${locale} page for the guide "${slug}"`);
  return page;
}

function listItem({ title, url, description }: LlmsLink): string {
  return `- [${title.replace(/[\\[\]]/g, '\\$&')}](${url}): ${description.replace(/\s+/g, ' ').trim()}`;
}

export function llmsIndex(locale: Locale, site: URL | undefined, copy: LlmsCopy): string {
  const origin = siteOf(site);
  const lines = [`# ${copy.title}`, '', `> ${copy.summary}`, '', copy.details];
  for (const section of guideSections) {
    lines.push('', `## ${section.title[locale]}`, '');
    for (const slug of section.guides) {
      const page = guidePage(slug, locale);
      lines.push(listItem({
        title: page.data.title,
        url: new URL(`${page.url}.md`, origin).href,
        description: page.data.seoDescription ?? page.data.description,
      }));
    }
  }
  lines.push('', '## Optional', '', ...copy.optional.map(listItem));
  return `${lines.join('\n')}\n`;
}

export function llmsFull(locale: Locale, site: URL | undefined): string {
  const origin = siteOf(site);
  return guideSections
    .flatMap((section) => section.guides)
    .map((slug) => {
      const page = guidePage(slug, locale);
      return `Source: ${new URL(page.url, origin).href}\n\n${guideMarkdown(page, origin)}`;
    })
    .join('\n');
}

export function plainText(body: string): Response {
  return new Response(body, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
}
