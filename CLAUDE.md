# Instructions for Claude working in this repo

Read this file and `docs/PLAN.md` before changing anything. `docs/PLAN.md` is the agreed plan: layout,
layers, what Nginx and Apache do, the day-2 maintenance demos, and the build order. A `docs/HANDOFF.md`
(what was asked, decided, tested, left out) is written at the end; once it exists, read it too.

This branch (`feat/nginx-apache`) is the follow-up to the Apache-only work (5 layers) on branch
`feat/cinc-policy`. That branch is the reference for anything copied from it; leave it as it is.
Leave the `feat/add_chef` branch alone too (an older, separate attempt).
`D:\Projects\DevOps\aws-lab-3` is a frozen backup copy of this work: don't work there.

## Who the user is and how to work with them
- They're learning CloudFormation. They know almost nothing about Chef/Cinc, or about Nginx in front
  of an app. When you explain, say what each thing does in plain words.
- They want explanations short, with no lost details, no filler and no jargon. Don't overstate.
- Keep changes simple. Don't go overboard. Build only what was asked. Offer ideas, don't build them.
- When a request is unclear, ask. Don't guess and build.
- Commit only when asked, on a separate feature branch. Never push without asking.
- When you show command output, mask the AWS account ID.
- Nginx rules are inspired by the EOS Nginx config, but use generic names only: no EOS domains, IPs or paths.

## Repo conventions (keep them)
- 3 layers, all deployed to the same stack, `lab-web`:
  - l1 `cf-templates/web-tier.yaml`: VPC lookup Lambda, security groups, instance role, launch template,
    Auto Scaling group of 2. Cinc installs Nginx (port 80) in front of Apache (127.0.0.1:8080).
  - l2 `web-tier-l2.yaml`: ALB, rolling update, Route 53 uptime check + alarm.
  - l3 `web-tier-l3.yaml`: observability (CloudWatch agent, log groups, metric filters, alarms,
    saved queries, dashboard).
- Each layer repeats every resource of the layers below it. A change to a shared resource goes into
  **every** layer that has it, with the same text.
- Comments in templates and cookbook files explain *why*, briefly, for a learner. Keep that style in new code.
- `cf-templates/lab-stack.sh` is the only entry point. It passes only the parameters a template
  declares (it greps for `^  ParamName:`).
- Use Cinc, not Chef, everywhere: Docker image `cincproject/workstation` locally, and `cinc-client` 18 on
  the instances. Policyfiles, not roles or environments. Run in local mode (`-z`); there's no Chef server.
- **Generate Chef files, don't make them by hand** (the user asked for this in lab-2 too): new recipes
  with `cinc generate recipe web <name>`, new templates with `cinc generate template web <name>`, run in
  Docker from `chef/cookbooks` (from inside the cookbook the header reads `Cookbook:: .`). Then fill in
  the generated file. Delete the `spec/` and `test/` stubs the generator adds (no Test Kitchen here).
- `chef/dist/` is gitignored. Run `bash lab-stack.sh chef` before every deploy (all layers use Cinc).
  `web.lock.json` is committed.

## AWS sandbox limits (KodeKloud playground, CLI profile `sandbox`)
- CloudFormation works only in us-east-1, us-east-2 and us-west-2 (an organization policy blocks the
  rest). The script uses **us-east-1**, which the Route 53 health check metrics also need.
- The account is wiped, and its ID changes, every session (about 3 hours). Hard-code nothing
  account-specific; the bucket name is built from the account ID at run time.
- IAM: roles can be created and passed to EC2. **Inline policies (`iam:PutRolePolicy`) are denied** →
  use `ManagedPolicyArns` only. **A role can be passed to Lambda only if it's named exactly
  `lambda_execution_role`** → deploys need `CAPABILITY_NAMED_IAM`, and only one stack at a time can
  hold that role.
- **EC2: t3.micro only.** A rule checker (`ConfigRuleCheckerSession` in CloudTrail) deleted a launch
  template version with t3.small about a minute after it was made, which broke a rolling update
  (UPDATE_ROLLBACK_FAILED). Don't use other instance types.
- **Lambda timeout: 10 seconds at most.** A higher value deploys, but the sandbox sends a warning.
- **`cloudwatch:DeleteAlarms` and `DeleteDashboards` are denied** → every alarm and the dashboard has
  `DeletionPolicy: Retain` + `UpdateReplacePolicy: Retain`, and no name property, so leftovers don't
  clash. Retained alarms pile up until the sandbox is reset. That's expected.
- Not known yet: whether deleting log groups or saved Logs Insights queries is denied too. If it is,
  give them Retain the same way. Found only by deploying l3.
- The IAM policy simulator needs an `aws:CurrentTime` context entry, and it can't see the
  organization policy. Expect more hidden denials: build in small steps and deploy after each one.

## How to check a change
1. `cfn-lint cf-templates/*.yaml` (must be clean) and `aws cloudformation validate-template`.
2. `bash lab-stack.sh chef`, then deploy with `bash lab-stack.sh up N`. A `CreationPolicy` only acts
   on create, so to test signals, `destroy` first.
3. Check the site through the ALB (l2 and up: `outputs` → AppUrl) or on the instances with SSM Run Command.
4. Report results as they are, including failures.
