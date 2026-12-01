import type { APIRoute } from 'astro';
import { llmsIndex, plainText } from '@/lib/llms.ts';

export const GET: APIRoute = ({ site }) =>
  plainText(
    llmsIndex('en', site, {
      title: 'Heeler Docs',
      summary:
        'Heeler is a free, open-source iPhone and iPad app that connects over SSH to Herdr TUI, Herdr desktop (Herdr Core), Tmux, or Rex on your own Mac, Linux, or Windows Host (Tmux on macOS and Linux only). Claude Code, Codex, and other coding agents keep running on the Host, and Heeler shows which one needs you and lets you answer in native Chat or the live terminal.',
      details:
        'Each link below is a guide as Markdown; the same URL without `.md` is its web page. Heeler needs iOS or iPadOS 18 or later.',
      optional: [
        { title: 'Heeler website', url: 'https://heeler.bybee.dev', description: 'The product site.' },
        {
          title: 'Heeler on the App Store',
          url: 'https://apps.apple.com/app/id6797263135',
          description: 'Free download for iPhone and iPad.',
        },
        {
          title: 'Heeler on GitHub',
          url: 'https://github.com/ZingerLittleBee/Heeler',
          description: 'Apache-2.0 source code, README, changelog, and issues.',
        },
        {
          title: 'Full documentation',
          url: 'https://docs.heeler.bybee.dev/llms-full.txt',
          description: 'Every guide above in one Markdown file.',
        },
        {
          title: '简体中文文档',
          url: 'https://docs.heeler.bybee.dev/zh/llms.txt',
          description: 'The same index for the Simplified Chinese guides.',
        },
      ],
    }),
  );
