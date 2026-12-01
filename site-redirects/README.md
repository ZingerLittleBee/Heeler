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

## Going live

Once, in this order:

1. Add the `heelerapp.com` and `heeler.si` zones to the Cloudflare account
   that holds `bybee.dev`, and wait until both are active.
2. Give `CLOUDFLARE_API_TOKEN` the same permissions on the `heelerapp.com`
   and `heeler.si` zones that it has on `bybee.dev`.
From step 3 until the merge, merge nothing else that deploys the landing or
docs site: those deploys still list the old hosts on `main` and would take them
back.

3. In the dashboard, add `heelerapp.com` as a custom domain of
   `heeler-landing` and `docs.heelerapp.com` of `heeler-docs`. Wait until
   both answer over HTTPS.
4. From this directory on the branch, after `npx --yes wrangler@4.122.0 login`,
   run `npx --yes wrangler@4.122.0 deploy` and accept the prompts that move
   `heeler.bybee.dev` and `docs.heeler.bybee.dev` to this Worker and replace
   any conflicting DNS records.
5. Merge. The landing and docs deploys then hold only the new hosts, and this
   job finds nothing to change.

Skipping steps 3 and 4 also works: CI detaches the old hosts from the sites
first and attaches them here a few minutes later, and they do not answer in
between. If this job then fails, is skipped because a site job failed, or is
cancelled by a newer push, the old hosts stay down until a later run deploys
it. Re-run the merge's workflow run, or push the fix for the failed site job.

Check each host afterwards:

```sh
curl -sI 'https://docs.heeler.bybee.dev/pairing?x=1'
curl -sI 'https://heeler.bybee.dev/ipad?x=1'
curl -sI https://www.heelerapp.com/ https://heeler.si/ https://www.heeler.si/
```

Each answers `301` with `location` on the new host, the same path and the
same query.
