---
status: accepted
---

# Serve the websites from heelerapp.com

The landing page lived at `heeler.bybee.dev` and the user guides at
`docs.heeler.bybee.dev`. Google shows one site name per domain, and it showed
"bybee.dev", an apex unrelated to the product. Search Console for 2026-11-09
to 2026-11-29 shows clicks only on brand queries such as "heeler herdr" and
"heeler for herdr". The plain name is taken: `heeler.com` belongs to another
company, Heeler Security, Inc., which holds a registered US HEELER trademark
(Reg. No. 7627836, class 42). On 2026-12-01 the maintainer
chose `heelerapp.com`, with `heeler.si` as an alias, so the product has a
domain and a site name of its own.

## Decision

- **New hosts.** The landing Worker (`heeler-landing`) serves
  `heelerapp.com` and the docs Worker (`heeler-docs`) serves
  `docs.heelerapp.com`, each as the only custom domain in its
  `wrangler.toml`. Canonical URLs, sitemaps, `robots.txt`, the llms files,
  JSON-LD, the READMEs and `heeler-pair` use the new hosts. The `WebSite`
  entities name `heelerapp.com` and `docs.heelerapp.com` as alternate names.
- **The app links the new docs host.** Settings' Documentation row, Chat's
  troubleshooting links and the Host update help links open
  `docs.heelerapp.com`. The paths and headings they name do not change.
- **One redirect Worker.** `site-redirects/` (`heeler-site-redirects`) holds
  `heeler.bybee.dev`, `docs.heeler.bybee.dev`, `www.heelerapp.com`,
  `heeler.si` and `www.heeler.si` as custom domains. Every request gets a 301
  to the same path and query on `https://docs.heelerapp.com` for the old docs
  host and on `https://heelerapp.com` for the others. A redirect without a
  fragment keeps the request's fragment, so the anchors in released apps'
  links still land on their headings.
- **Deploy order.** The Cloudflare workflow deploys the redirect Worker after
  the landing and docs jobs. Wrangler replaces a Worker's whole set of custom
  domains on deploy, so those jobs release the old hosts first. Without a
  terminal, wrangler 4.122.0 also moves a custom domain another Worker holds,
  so the order is for a predictable cut rather than to avoid a failure. The
  one-time go-live steps, which avoid the gap between the two deploys, are in
  [site-redirects/README.md](../../site-redirects/README.md).
- **What stays on bybee.dev.** The Push Relay keeps `heeler-apns.bybee.dev`
  and the transitional `herdr-apns.bybee.dev` (ADR 0008). Deployed plugins
  and Host Helpers post there, and the app writes the relay URL to the Host
  during Notification Registration, so moving it would need its own
  migration, as the `herdr-apns` rename did. Bundle identifiers, App Group and
  Keychain services keep their `dev.bybee` prefix.
- **Old URLs redirect indefinitely.** Released apps, the published
  `heeler-pair` package, search results and other sites link the old hosts.
  The `bybee.dev` zone keeps both hostnames on the redirect Worker for good.

## Consequences

Search engines see permanent redirects from every old URL to its new
equivalent. Search Console's Change of Address moves each old host as its own
property, `heeler.bybee.dev` to `heelerapp.com` and `docs.heeler.bybee.dev` to
`docs.heelerapp.com`, once one account owns all four. Google asks for the
redirects to stay at least 180 days; these stay for good.

The Cloudflare account now needs three zones (`heelerapp.com`, `heeler.si`
and `bybee.dev`), and the CI token needs access to all three. Each domain's
renewal now keeps a part of the product reachable: losing `bybee.dev` breaks
released apps' docs links and the Push Relay, and losing `heelerapp.com`
breaks the sites.

Moving again would repeat this migration and leave a second chain of
redirects. App Store Connect's marketing, support and privacy URLs, the
GitHub repository homepage and the `heeler-pair` npm page are set outside
the repository; npm shows the new links after the next `heeler-pair`
release.
