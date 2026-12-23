# aws-lab

A small web tier on AWS, built with CloudFormation in 5 layers. Each layer is one template that
adds a few resources to the one before it, so you can deploy, read and tear down one step at a time.
The web servers are configured with **Cinc** (the free build of Chef) from a **Policyfile**.

## What gets built

| Layer | Template | Adds |
|---|---|---|
| 1 | `web-tier.yaml` | 2 security groups: the load balancer accepts HTTP from anywhere; the web servers accept HTTP only from the load balancer. |
| 2 | `web-tier-l2.yaml` | A Lambda function that finds the default VPC and 2 of its subnets in different zones. An instance role (Session Manager + S3 read). A launch template whose start-up script installs Cinc and applies the policy. An Auto Scaling group of 2 instances. |
| 3 | `web-tier-l3.yaml` | An Application Load Balancer in front of the group. Rolling updates: a config change replaces instances one at a time. A Route 53 uptime check on the load balancer, with a CloudWatch alarm. |
| 4 | `web-tier-l4.yaml` | An SNS topic (optional email), alarms for unhealthy hosts, 5xx errors, slow responses and low capacity, and a dashboard. |
| 5 | `web-tier-l5.yaml` | A target tracking policy: the group grows from 2 to 3 instances when traffic is high. |

Each template contains everything from the layers below it. Deploying a higher layer updates the
same stack (`lab-web`); deploying a lower one removes what the higher layers added.

### How the pieces depend on each other

```
Lookup role → Lookup function → DefaultNetwork (VPC + 2 subnets)
                                   ├→ ALB security group → Web security group ─┐
Instance role → Instance profile ──┼────────────────────────────────────────────┴→ Launch template
                                   └→ Load balancer → Target group → Listener ──→ Auto Scaling group
                                                                                    ├→ Uptime check → Uptime alarm
                                                                                    └→ Scaling policy (layer 5)
```

### How an instance gets configured

1. `bash lab-stack.sh chef` builds `chef/dist/web-<revision>.tgz`: the Policyfile's lock file plus the cookbook.
2. `up` uploads that archive to an S3 bucket and passes its location to the template.
3. At first boot, each instance installs Cinc, downloads the archive and runs `cinc-client -z`
   (local mode, no Chef server). The recipe installs Apache, keeps it running and writes a page
   showing a message, the instance ID and the availability zone.
4. The instance then reports success or failure to CloudFormation (`cfn-signal`). The stack waits for
   2 successes, so "complete" means both servers are actually serving.

## Chef files, in short

| File | What it is |
|---|---|
| `chef/cookbooks/web/recipes/default.rb` | The recipe: Apache installed, enabled, running; the page written from a template. Each line is a desired state. Cinc changes only what differs, so running it again is safe. |
| `chef/cookbooks/web/templates/index.html.erb` | The page, with placeholders. |
| `chef/cookbooks/web/attributes/default.rb` | Default settings (the page message). |
| `chef/policyfiles/web.rb` | The policy: which recipe to run, and a message that overrides the default. |
| `chef/policyfiles/web.lock.json` | Generated. Pins exact cookbook versions, so every instance runs the same code. |

The cookbook was created with `cinc generate cookbook`. All Cinc commands run in Docker
(`cincproject/workstation`), so nothing has to be installed locally.

## Requirements

- AWS CLI v2 with a profile named `sandbox` (change `PROFILE` / `REGION` at the top of `cf-templates/lab-stack.sh` for another account).
- Docker (for the Cinc workstation image).
- Bash (Git Bash on Windows).
- Optional: `cfn-lint` to check templates.

The templates were written for a restricted sandbox account (KodeKloud). That's why:
- they deploy to `us-east-1`;
- they use only AWS-managed IAM policies;
- the Lambda role is named `lambda_execution_role`;
- the Lambda function's timeout is 10 seconds, the most the sandbox allows;
- alarms and the dashboard are kept when the stack is deleted.

In a normal account, you can remove the `DeletionPolicy: Retain` / `UpdateReplacePolicy: Retain` lines.

## Usage

Run from `cf-templates/`:

```bash
bash lab-stack.sh chef          # build the policy archive (needed before layer 2+)
bash lab-stack.sh up 5          # deploy (or update to) a layer: 1-5
bash lab-stack.sh outputs       # URLs and IDs
bash lab-stack.sh status        # stack status and resources
bash lab-stack.sh down 3        # go back to a lower layer
bash lab-stack.sh destroy       # delete the stack and the policy bucket
```

To get alarm emails: `ALARM_EMAIL=you@example.com bash lab-stack.sh up 5`, then confirm the subscription email.

## Demos (layer 3 and up)

**Autoscaling (layer 5).** In one terminal run `bash lab-stack.sh watch`, in another `bash lab-stack.sh load 8`.
The group goes from 2 to 3 instances about 5–6 minutes after traffic starts. Scaling back in takes about 15 minutes.

**Uptime alarm.** `bash lab-stack.sh outage` stops Apache on every instance. It first pauses the
group's own health checks; otherwise the group would replace the instances before the alarm fires.
The uptime alarm goes to ALARM after about 3–4 minutes (see `watch`).
Run it only when every instance is in service.

**Recovery with Cinc.** `bash lab-stack.sh recover` runs Cinc on every instance. Cinc sees that
Apache isn't running, starts it and changes nothing else. The site comes back at once; the alarm
returns to OK a few minutes later.

**Rolling out a config change.** Edit the message in `chef/policyfiles/web.rb`, then:

```bash
bash lab-stack.sh chef && bash lab-stack.sh up 5
```

CloudFormation replaces instances one at a time, waiting for each new one to report success.
At least 1 instance stays in service the whole time.
(`chef` runs `cinc update` once a lock file exists. `cinc install` would ignore your Policyfile edits.)

## Costs

The resources run by the hour (2–3 t3.micro instances, a load balancer). The Route 53 health check costs about $0.50 a month. Run `destroy` when you're done.
