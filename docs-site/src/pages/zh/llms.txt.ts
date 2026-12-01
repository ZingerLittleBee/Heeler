import type { APIRoute } from 'astro';
import { llmsIndex, plainText } from '@/lib/llms.ts';

export const GET: APIRoute = ({ site }) =>
  plainText(
    llmsIndex('zh', site, {
      title: 'Heeler 文档',
      summary:
        'Heeler 是一款免费、开源的 iPhone 和 iPad 应用，通过 SSH 连接你自己的 Mac、Linux 或 Windows 主机上的 Herdr TUI、Herdr 桌面端（Herdr Core）、Tmux 或 Rex（Tmux 仅支持 macOS 和 Linux）。Claude Code、Codex 等编程 Agent 继续在主机上运行，Heeler 告诉你哪个 Agent 在等你，并让你在原生 Chat 或实时终端中回复。',
      details:
        '下面每个链接都是一篇指南的 Markdown 原文，去掉 `.md` 即为对应网页。Heeler 需要 iOS 或 iPadOS 18 或更新版本。中国大陆 App Store 暂未上架 Heeler，可以通过 TestFlight 安装。',
      optional: [
        { title: 'Heeler 官网', url: 'https://heeler.bybee.dev', description: '产品介绍。' },
        {
          title: 'App Store 上的 Heeler',
          url: 'https://apps.apple.com/app/id6797263135',
          description: '面向 iPhone 和 iPad 免费下载；中国大陆 App Store 暂未上架。',
        },
        {
          title: 'TestFlight',
          url: 'https://testflight.apple.com/join/aXSxRn4r',
          description: '在尚未上架 App Store 的国家和地区，可以通过 TestFlight 安装 Heeler。',
        },
        {
          title: 'GitHub 上的 Heeler',
          url: 'https://github.com/ZingerLittleBee/Heeler',
          description: 'Apache-2.0 许可的源代码、README、更新日志和 Issue。',
        },
        {
          title: '完整文档',
          url: 'https://docs.heeler.bybee.dev/zh/llms-full.txt',
          description: '上面所有中文指南合并成的一份 Markdown 文件。',
        },
        {
          title: 'English documentation',
          url: 'https://docs.heeler.bybee.dev/llms.txt',
          description: '英文指南的同一份索引。',
        },
      ],
    }),
  );
