import { execFileSync } from 'node:child_process';
import { guidesDir } from './guides.ts';

function sourceFileOf(pathname: string): string {
  const path = pathname.length > 1 ? pathname.replace(/\/+$/, '') : pathname;
  if (path === '/' || path === '') return 'docs-site/content/index.mdx';
  if (path === '/zh') return 'docs-site/content/zh/index.mdx';
  if (path.startsWith('/zh/')) return `${guidesDir}/zh/${path.slice(4)}.md`;
  return `${guidesDir}/${path.slice(1)}.md`;
}

export function lastModified(repoRoot: string, pathname: string): string | undefined {
  try {
    const date = execFileSync('git', ['log', '-1', '--format=%cI', '--', sourceFileOf(pathname)], {
      cwd: repoRoot,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();
    return date === '' ? undefined : date;
  } catch {
    return undefined;
  }
}
