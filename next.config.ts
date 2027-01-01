const nextConfig = {
  async rewrites() {
    return [{
      source: "/sitemap-:section(pages|works|authors|collections)-:page(\\d+).xml",
      destination: "/sitemaps/:section/:page.xml",
    }];
  },
  experimental: {
    serverActions: {
      // Large literary works can exceed the default 1 MB Server Action payload
      // once content_blocks are submitted from the block editor. Keep this high
      // enough for long public-domain works, but not unlimited.
      bodySizeLimit: "32mb",
    },
  },
  images: {
    // No raw Storage URL or private media route is optimizer-admissible.
    // Only session-independent catalogue images and bundled static assets.
    localPatterns: [
      { pathname: "/api/media/catalogue" },
      { pathname: "/brand/**", search: "" },
      { pathname: "/icons/**", search: "" },
      { pathname: "/_next/static/media/**", search: "" },
      { pathname: "/app-icon-192x192.png", search: "" },
      { pathname: "/app-icon-512x512.png", search: "" },
      { pathname: "/apple-touch-icon.png", search: "" },
      { pathname: "/apple-touch-icon-180x180.png", search: "" },
      { pathname: "/favicon-16x16.png", search: "" },
      { pathname: "/favicon-32x32.png", search: "" },
      { pathname: "/favicon-48x48.png", search: "" },
      { pathname: "/favicon.svg", search: "" },
    ],
    remotePatterns: [],
    minimumCacheTTL: 60,
  },
};

export default nextConfig;
