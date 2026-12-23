# Instructions for Claude working in this repo

Read this file and `docs/HANDOFF.md` before changing anything. `docs/HANDOFF.md` records what was
asked, what was decided and why, what was tested, and what was deliberately left out.

## Who the user is and how to work with them
- They're learning CloudFormation. They know almost nothing about Chef/Cinc. When you explain,
  say what each thing does in plain words.
- They want explanations short, with no lost details, no filler and no jargon. Don't overstate.
- Keep changes simple. Don't go overboard. Build only what was asked. Offer ideas, don't build them.
- When a request is unclear, ask. Don't guess and build.
- Commit only when asked, on a separate feature branch. Never push without asking.
- Leave the `feat/add_chef` branch alone (an older, separate attempt).
- When you show command output, mask the AWS account ID.

## Repo conventions (keep them)
- 5 layers: `cf-templates/web-tier.yaml` (l1), then `web-tier-l2.yaml` … `web-tier-l5.yaml`. Each one
  repeats every resource of the layers below it. A change to a shared resource goes into **every**
  layer from 2 (or 3) up to 5, with the same text. All layers deploy to the same stack, `lab-web`.
- Comments in templates explain *why*, briefly, for a learner. Keep that style in new code.
- `cf-templates/lab-stack.sh` is the only entry point (up/down/destroy/status/outputs/chef/watch/load/outage/recover).
  It passes only the parameters a template declares (it greps for `^  ParamName:`).
- Use Cinc, not Chef, everywhere: Docker image `cincproject/workstation` locally, and `cinc-client` 18 on
  the instances. Policyfiles, not roles or environments. Run in local mode (`-z`); there's no Chef server.
- `chef/dist/` is gitignored. Run `bash lab-stack.sh chef` before deploying layer 2 or higher.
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
- **Lambda timeout: 10 seconds at most.** A higher value deploys, but the sandbox sends a warning.
- **`cloudwatch:DeleteAlarms` and `DeleteDashboards` are denied** → every alarm and the dashboard has
  `DeletionPolicy: Retain` + `UpdateReplacePolicy: Retain`, and no name property, so leftovers don't
  clash. Retained alarms pile up until the sandbox is reset. That's expected.
- The IAM policy simulator needs an `aws:CurrentTime` context entry, and it can't see the
  organization policy. Expect more hidden denials: build in small steps and deploy after each one.

## How to check a change
1. `cfn-lint cf-templates/*.yaml` (must be clean) and `aws cloudformation validate-template`.
2. Deploy to the sandbox with `bash lab-stack.sh up N`. A `CreationPolicy` only acts on create, so to
   test signals, `destroy` first.
3. Check the page through the ALB (`outputs` → AppUrl) or on the instances with SSM Run Command.
4. Report results as they are, including failures.
