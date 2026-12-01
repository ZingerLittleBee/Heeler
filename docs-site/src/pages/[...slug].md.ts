import type { APIRoute, GetStaticPaths } from 'astro';
import { guideMarkdown } from '@/lib/llms.ts';
import { source } from '@/lib/source.ts';

// Each guide's Markdown at /<slug>.md, for the "Copy Markdown" and "Open"
// page actions (src/components/docs.tsx). The site's own MDX pages have none.
export const getStaticPaths = (() =>
  source
    .getPages()
    .filter((page) => page.data.entry.collection === 'guides')
    .map((page) => ({ params: { slug: page.url.slice(1) }, props: { page } }))) satisfies GetStaticPaths;

type Props = ReturnType<typeof getStaticPaths>[number]['props'];

export const GET: APIRoute<Props> = ({ props: { page }, site }) =>
  new Response(guideMarkdown(page, site), { headers: { 'Content-Type': 'text/markdown; charset=utf-8' } });
