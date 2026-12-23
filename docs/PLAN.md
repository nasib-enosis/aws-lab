# aws-lab-3: Nginx in front of Apache, built with CloudFormation + Cinc (Chef)

## Context
aws-lab-2 (`D:\Projects\DevOps\aws-lab-2`) works: 5 CloudFormation layers, an Auto Scaling group of
Apache servers behind a load balancer, configured by Cinc from a Policyfile, with alarms and scaling.
The next learning step must have **Nginx and Apache working together**, with Nginx rules inspired by
the EOS Nginx config, plus some observability, and a clear demo of **looking after the servers after
the first set-up**. One step up from lab-2, not much more. Deadline: tonight.
Same KodeKloud sandbox (us-east-1, profile `sandbox`, all lab-2 workarounds apply).

## Layout (same server)
```
Internet → ALB :80 → instance (x2): Nginx :80 ──┬─ answers some paths itself (redirects, 410, 404, static files)
                                                 └─ passes the rest to Apache 127.0.0.1:8080
             CloudWatch agent on each instance → logs + memory/disk metrics → CloudWatch
```
Apache listens only on the machine itself, so it can't be reached from outside (EOS shape: Nginx in
front of the app).

## Layers
| Layer | Template | Adds |
|---|---|---|
| 1 | `web-tier.yaml` | From lab-2 l2: VPC lookup Lambda, security groups, instance role, launch template, ASG of 2. Cinc installs Nginx + Apache. |
| 2 | `web-tier-l2.yaml` | ALB (health check on `/`, so it goes through both Nginx and Apache), rolling update, Route 53 uptime check + alarm (from lab-2 l3). |
| 3 | `web-tier-l3.yaml` | **Observability**: CloudWatch agent, log groups, metric filters, alarms, saved log queries, dashboard. |

## What the app does
**Apache (the "app")**
- Home page: instance ID, AZ, config version, the client IP it got from Nginx, the request ID.
- `/api/info` → small JSON (instance, AZ, version). Written by Cinc from a template.

**Nginx (in front), EOS-inspired, generic names only (no EOS domains, IPs or paths)**
- Redirects (301) and removed pages (410) from lists in the Policyfile.
- Scanner paths (`/.env`, `/wp-login.php`, `*.php`, `/cgi-bin/`) → 404 from Nginx; Apache never sees them. `/.well-known/` left alone.
- `/robots.txt` and `/static/` served from disk by Nginx, with cache headers (`expires`).
- Short cache of Apache's answers (`proxy_cache`, 10 s) with an `X-Cache-Status: HIT/MISS` header.
- Per-client request limit (`limit_req`), excess → 429.
- Friendly maintenance page when Apache is down (`error_page 502 503`) instead of Nginx's default error.
- Request ID: Nginx creates one per request (`$request_id`), sends it to Apache and back to the client.
  Both logs record it → one request can be followed across Nginx and Apache.
- Detailed access log (like EOS `main_ext`): status, request time, Apache's response time, cache status, request ID.

## Observability (layer 3)
Kept to things CloudFormation can create directly; no extra tools.
- CloudWatch agent (managed policy `CloudWatchAgentServerPolicy`), installed and configured by Cinc
  (`recipes/monitoring.rb`). Ships Nginx access + error logs and Apache access + error logs; sends
  memory and disk use.
- Metric filters on the Nginx access log: 5xx count, 429 count, blocked-scanner count, slow requests
  (Apache time > 1 s).
- Alarms: 5xx high, memory high, disk high (Retain, as in lab-2).
- Saved Logs Insights queries (`AWS::Logs::QueryDefinition`): status codes per minute, top paths,
  slowest requests, top blocked scanner paths, follow one request ID.
- Dashboard: requests by status, 5xx, 429, cache hits vs misses, Apache response time, memory, disk.

Risk: the sandbox may deny deleting log groups or saved queries (as it does alarms). If so, add Retain
the same way. Found only by deploying.

## ★ Looking after the servers after set-up (day-2 maintenance)
The main Chef lesson: the recipes are not a one-time install script. They describe how the servers
should **stay**, and can be run again at any time.

| # | Situation | How it's handled | Demo command |
|---|---|---|---|
| 1 | Someone changes a server by hand (edits the Nginx config, stops Apache) | A timer runs Cinc every 10 minutes and puts it back. Cinc output lists only what it fixed. | `bash lab-stack.sh drift` (breaks one instance), wait or `recover` |
| 2 | Add a redirect / removed page | One line in `chef/policyfiles/web.rb`, bump `version`, push to running servers. Cinc rewrites the Nginx config and **reloads Nginx only**; Apache is untouched, no downtime. | `bash lab-stack.sh apply` |
| 3 | A broken Nginx config is pushed | Cinc tests it (`nginx -t`) before writing it. Refused; the old config keeps running. | `bash lab-stack.sh apply` with a deliberate typo |
| 4 | Undo a change | Revert `web.rb` in git, `apply` again. Page/JSON shows the version, so you can see it went back. | `git checkout`, `apply` |
| 5 | Bigger change that should start on fresh servers | Rolling replacement, one server at a time, site stays up (lab-2 feature). | `bash lab-stack.sh up 3` |
| 6 | A new server joins | It configures itself from the same policy; nothing to do by hand. | `bash lab-stack.sh scale 3` |
| 7 | Package updates (security fixes for Nginx/Apache) | Attribute `upgrade_packages` in the policy: when true, Cinc upgrades both packages and restarts them. | `apply` with it set to true |

`apply` = build archive, upload to S3, run Cinc on every instance over SSM (Session Manager).
How to tell 2 vs 5: push in place for config changes; replace servers for things that change the
machine itself (AMI, instance type, start-up script).

Observability ties in: during 1, 3 and 5 the dashboard and logs show whether users saw errors.

## What's new compared with lab-2 (for the README)
- **Cinc**: several recipes (`apache`, `nginx`, `monitoring`) joined by `include_recipe`; notifications
  (config changed → reload); `verify` before writing a config; rules as data (lists looped in a
  template); run on a timer; package upgrade controlled by an attribute.
- **CloudFormation**: CloudWatch Logs, metric filters, saved queries, more dashboard widgets; a
  parameter feeding the agent's log group name to the instances.

## Files (new repo `D:\Projects\DevOps\aws-lab-3`)
- Copy from lab-2 and change: `cf-templates/lab-stack.sh`, lab-2 `web-tier-l2.yaml` → l1,
  lab-2 `web-tier-l3.yaml` → l2, alarm/dashboard parts of lab-2 l4 → base for l3,
  `chef/policyfiles/web.rb`, `chef/cookbooks/web/`, `chef/.gitignore`, `CLAUDE.md` (rules + sandbox limits; new layer list).
- Don't copy: `chef/dist/`, `web.lock.json` (regenerated), `scaling/`, `docs/HANDOFF.md` (new one at the end).
- New in the cookbook: `recipes/apache.rb`, `recipes/nginx.rb`, `recipes/monitoring.rb`, `recipes/timer.rb`
  (create with `cinc generate recipe`), templates for the Nginx site, Apache port/log format, robots.txt,
  maintenance page, `/api/info`, CloudWatch agent config, systemd timer.
- UserData: unchanged from lab-2 (Cinc install with retries, S3 archive, `cinc-client -z`, `cfn-signal`).
  Nginx, Apache and the CloudWatch agent are all in the Amazon Linux 2023 repos.
- `lab-stack.sh` new commands: `test` (curl each path, print status + headers), `apply`, `drift`, `scale N`.

## Build order (deploy and test after each step; stop where time runs out)
1. Repo set-up, copy files. Apache on 127.0.0.1:8080 + basic Nginx proxy. Deploy l1, check over SSM.
2. Nginx rules, static files, cache, limit, maintenance page, request ID, log format. `apply` + `test`.
3. l2 (ALB, uptime). Maintenance demos 2–6.
4. Timer (demo 1) and package upgrade (demo 7).
5. l3 observability.
6. README (maintenance section highlighted) + HANDOFF. Commit on a feature branch only when asked.

Steps 1–3 are the minimum for a demo. 4 and 5 are added if they go smoothly.

## Verification
- `cfn-lint cf-templates/*.yaml` clean; `aws cloudformation validate-template`.
- `bash lab-stack.sh chef && bash lab-stack.sh up N`: 2 SUCCESS signals.
- `bash lab-stack.sh test` through the ALB: `/` 200 with `X-Request-ID` and `X-Cache-Status`,
  `/api/info` 200 JSON, `/old-page` 301, `/removed-page` 410, `/.env` 404, `/robots.txt` 200.
- Over SSM: `nginx -t` passes; `curl 127.0.0.1:8080` works on the instance; port 8080 closed from outside.
- Each maintenance demo run once; results written down as they are.
- l3: log streams appear; metric filters count during `outage` and `load`; saved queries return rows.
- `destroy` at the end.

## Switching to the new repo (VS Code)
1. Approve this plan; I create `D:\Projects\DevOps\aws-lab-3` and copy this plan there as `docs/PLAN.md`.
   (Right now I may only write this plan file, so nothing is created yet.)
2. In VS Code: **File → New Window**, then **File → Open Folder… → `D:\Projects\DevOps\aws-lab-3`**.
3. Open the Claude Code panel in that window, start a new conversation and type:
   `Read CLAUDE.md and docs/PLAN.md, then do build step 1.`
4. That session works only in the new folder; this EOS workspace stays untouched.
