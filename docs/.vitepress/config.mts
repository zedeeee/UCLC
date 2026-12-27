import { defineConfig } from 'vitepress'

export default defineConfig({
  lang: 'zh-CN',
  title: 'UCLC 使用手册',
  description: '像 AutoCAD 一样使用 CATIA V5 —— 终端用户安装、配置、功能与排障手册',
  base: '/UCLC/',
  cleanUrls: true,
  lastUpdated: true,
  srcExclude: ['README.zh-CN.md'],
  head: [
    ['link', { rel: 'icon', type: 'image/png', href: '/UCLC/icon/color-icon64.png' }],
    ['link', { rel: 'icon', type: 'image/x-icon', href: '/UCLC/icon/UCLC.ico' }]
  ],
  themeConfig: {
    siteTitle: 'UCLC 手册',
    logo: '/icon/color-icon64.png',
    nav: [
      { text: '快速开始', link: '/getting-started/install' },
      { text: '核心功能', link: '/features/connection-modes' },
      { text: '速查参考', link: '/reference/shortcuts' },
      { text: 'FAQ 与排障', link: '/troubleshooting/faq' },
      { text: '更新日志', link: '/releases/v3.2.1' }
    ],
    sidebar: [
      {
        text: '快速开始',
        items: [
          { text: '安装与环境准备', link: '/getting-started/install' },
          { text: '首次运行与窗口识别', link: '/getting-started/first-run-window-setup' },
          { text: '配置目录与版本迁移', link: '/getting-started/migration-and-config' }
        ]
      },
      {
        text: '核心功能',
        items: [
          { text: '三种连接模式', link: '/features/connection-modes' },
          { text: 'Bifrost 多实例配置', link: '/features/bifrost-setup' },
          { text: '命令、别名与预设词典', link: '/features/commands-and-presets' },
          { text: '命令盲打 HUD', link: '/features/hud' },
          { text: 'CATIA 选边智能推荐', link: '/features/edge-advisor' },
          { text: '中键增强与滚轮快捷键', link: '/features/middle-button-and-wheel' },
          { text: '其他效率亮点', link: '/features/productivity-extras' }
        ]
      },
      {
        text: '速查参考',
        items: [
          { text: '快捷键总表', link: '/reference/shortcuts' },
          { text: '设置中心地图', link: '/reference/settings-map' },
          { text: '进阶配置与维护工具', link: '/reference/advanced-config' }
        ]
      },
      {
        text: '故障排查',
        items: [
          { text: '热点 FAQ', link: '/troubleshooting/faq' },
          { text: '排障自查与反馈', link: '/troubleshooting/diagnostics' }
        ]
      },
      {
        text: '更新日志',
        items: [
          { text: 'v3.2.1', link: '/releases/v3.2.1' }
        ]
      }
    ],
    socialLinks: [
      { icon: 'github', link: 'https://github.com/zedeeee/UCLC' }
    ],
    editLink: {
      pattern: 'https://github.com/zedeeee/UCLC/edit/v3-dev/docs/:path',
      text: '在 GitHub 上编辑此页'
    },
    search: {
      provider: 'local',
      options: {
        translations: {
          button: { buttonText: '搜索手册', buttonAriaLabel: '搜索手册' },
          modal: {
            noResultsText: '未找到相关内容',
            resetButtonTitle: '清空查询',
            footer: { selectText: '选择', navigateText: '切换', closeText: '关闭' }
          }
        }
      }
    },
    outline: {
      level: [2, 3],
      label: '本页目录'
    },
    docFooter: {
      prev: '上一页',
      next: '下一页'
    },
    lastUpdated: {
      text: '最后更新'
    },
    returnToTopLabel: '回到顶部',
    sidebarMenuLabel: '菜单',
    darkModeSwitchLabel: '外观'
  }
})
