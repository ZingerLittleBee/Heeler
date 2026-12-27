# Site redirects

A Cloudflare Worker (`heeler-site-redirects`) that answers every request on
the retired and alias hosts with a permanent 301 to the same path and query on
the current site ([ADR 0069](../docs/adr/0069-serve-the-websites-from-heelerapp-com.md)).
It has no dependencies, no build step and no state.

| Host | Redirects to |
| --- | --- |
| `docs.heeler.bybee.dev` | `https://docs.heelerapp.com` |
| `heeler.bybee.dev` | `https://heelerapp.com` |
| `www.heelerapp.com` | `https://heelerapp.com` |
| `heeler.si` | `https://heelerapp.com` |
| `www.heeler.si` | `https://heelerapp.com` |

The hosts are custom domains in `wrangler.toml`. Released apps, the npm
package and search results still link the `bybee.dev` hosts, so keep them
here for good. The Push Relay hosts stay on `bybee.dev` and are not part of
this Worker.

## Deployment

`.github/workflows/cloudflare.yml` deploys this Worker on every push to
`main` that runs the workflow, once the landing and docs jobs pass. The deploy
is idempotent and takes seconds, so a later run makes up for one that did not
finish. It runs the wrangler version that
`landing/package-lock.json` pins, through `npx`, so this directory has no
lockfile. It uses the same `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`
secrets as the sites.

Without a terminal, wrangler 4.122.0 attaches each custom domain even when
another Worker holds it or a DNS record already uses the name. A deploy
replaces the Worker's whole set of custom domains, so the landing and docs
deploys detach the old hosts from those Workers.

## Checking the hosts

Check each host after a deploy:

```sh
curl -sI 'https://docs.heeler.bybee.dev/pairing?x=1'
curl -sI 'https://heeler.bybee.dev/ipad?x=1'
curl -sI https://www.heelerapp.com/ https://heeler.si/ https://www.heeler.si/
```

Each answers `301` with `location` on the new host, the same path and the
same query.
