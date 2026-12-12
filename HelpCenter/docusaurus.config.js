const {themes: prismThemes} = require('prism-react-renderer');

/** @type {import('@docusaurus/types').Config} */
const config = {
  title: 'Ohm Help',
  tagline: 'Help articles for Ohm.',
  favicon: 'img/ohm-favicon.svg',
  url: 'https://ohm.invalid',
  baseUrl: '/guides/',
  organizationName: 'ohm-browser',
  projectName: 'Ohm-Website',
  trailingSlash: true,
  onBrokenLinks: 'throw',
  markdown: {
    hooks: {
      onBrokenMarkdownLinks: 'throw',
    },
  },
  i18n: {
    defaultLocale: 'en',
    locales: ['en'],
  },
  plugins: [require.resolve('./plugins/help-search-index')],
  headTags: [
    {tagName: 'link', attributes: {rel: 'icon', href: '/favicon.ico', sizes: '48x48'}},
    {tagName: 'link', attributes: {rel: 'apple-touch-icon', href: '/assets/apple-touch-icon.png'}},
  ],
  presets: [
    [
      'classic',
      {
        docs: {
          routeBasePath: '/',
          sidebarPath: require.resolve('./sidebars.js'),
          breadcrumbs: true,
          showLastUpdateAuthor: false,
          showLastUpdateTime: false,
        },
        blog: false,
        theme: {
          customCss: require.resolve('./src/css/custom.css'),
        },
        sitemap: {
          changefreq: 'weekly',
          priority: 0.7,
        },
      },
    ],
  ],
  themeConfig: {
    image: 'https://ohm.invalid/assets/og-card.jpg',
    metadata: [
      {
        name: 'description',
        content: 'Help articles for Ohm on Mac, iPad, and iPhone.',
      },
      {name: 'theme-color', content: '#FBF5E6'},
    ],
    colorMode: {
      defaultMode: 'light',
      disableSwitch: true,
      respectPrefersColorScheme: false,
    },
    navbar: {
      title: 'Ohm Help',
      logo: {
        alt: 'Ohm',
        src: 'img/ohm-logo.svg',
      },
      items: [
        {type: 'docSidebar', sidebarId: 'helpSidebar', position: 'left', label: 'Articles'},
        {to: '/keyboard-shortcuts/', label: 'Shortcuts', position: 'left'},
        {to: '/extension-api-compatibility/', label: 'Compatibility', position: 'left'},
        {href: 'https://ohm.invalid/', label: 'Product site', position: 'right'},
        {href: 'https://ohm.invalid/support/', label: 'Support', position: 'right'},
        {href: 'https://github.com/0xCUB3/ohm/releases/latest', label: 'Download for Mac', position: 'right', className: 'navbar-download'},
      ],
    },
    docs: {
      sidebar: {
        hideable: true,
        autoCollapseCategories: false,
      },
    },
    footer: {
      style: 'light',
      links: [
        {
          title: 'Ohm',
          items: [
            {label: 'Product site', href: 'https://ohm.invalid/'},
            {label: 'Download for Mac', href: 'https://github.com/0xCUB3/ohm/releases/latest'},
            {label: 'iPhone & iPad TestFlight', href: 'https://testflight.apple.com/join/vV1CM49Q'},
          ],
        },
        {
          title: 'Help',
          items: [
            {label: 'All articles', to: '/'},
            {label: 'Keyboard shortcuts', to: '/keyboard-shortcuts/'},
            {label: 'Split View', to: '/split-view/'},
            {label: 'Extension compatibility', to: '/extension-api-compatibility/'},
            {label: 'Support', href: 'https://ohm.invalid/support/'},
          ],
        },
        {
          title: 'Community',
          items: [
            {label: 'GitHub Issues', href: 'https://github.com/0xCUB3/ohm/issues/new/choose'},
            {label: 'r/OhmBrowser', href: 'https://www.reddit.com/r/OhmBrowser'},
            {label: 'Discord', href: 'https://discord.gg/gjrM5qMB6x'},
            {label: 'Donate', href: 'https://ko-fi.com/pauljoda/tiers'},
            {label: 'Privacy', href: 'https://ohm.invalid/privacy/'},
            {label: 'Press kit', href: 'https://ohm.invalid/press/'},
          ],
        },
      ],
      copyright: `© ${new Date().getFullYear()} Paul Davis.`,
    },
    prism: {
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula,
    },
  },
};

module.exports = config;
