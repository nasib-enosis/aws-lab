# Handoff: what was asked, decided, built and tested

This is the history of the work on branch `feat/cinc-policy` (December 2026), so a later Claude session
can continue without drifting. Read `CLAUDE.md` first: it has the working rules and the sandbox limits.

## Starting point (before this work, on `main`)
- Layers 1–5 already existed:
  - l1: security groups;
  - l2: launch template + Auto Scaling group, configured by a bash start-up script;
  - l3: load balancer;
  - l4: SNS, alarms, dashboard;
  - l5: target tracking scaling.
- VPC and subnet IDs were hard-coded parameters, and the stack was in ap-southeast-2.
- `feat/add_chef` (on the remote) is an older, separate attempt. **Leave it as it is.**

## What the user asked for, in order
1. **Explain the repo**: what each part does, what depends on what. Short, complete, no jargon.
2. **Improvements, first at layer 2 only:**
   - use Chef **with Policyfiles**, applied from UserData, with the cookbook created by the generator
     (`chef generate` / `cinc generate`);
   - add a Route 53 uptime check with a CloudWatch alarm on its result;
   - find the default VPC and 2 subnets in different AZs instead of hard-coding them.

   Questions answered along the way:
   - *Does the l2 group launch instances?* Yes, 2 of them.
   - *Can SSH replace the instance profile?* Skipped: the role can be attached, so Session Manager is the way in.

   Choices the user made:
   - Cinc rather than Chef;
   - the Cinc workstation as a Docker image;
   - a **Lambda function** for the VPC lookup;
   - the uptime check designed then, built at l3.
3. **Then, on a separate branch** (`feat/add_chef` untouched), after a sandbox reset: simple
   improvements up to l5 ("don't go overboard, keep it simple"). The user confirmed:
   1. keep the lower layers repeated in the higher ones;
   2. build the Route 53 uptime check;
   3. rolling update, "if it's not that complicated and demonstrates what Chef can do";
   4. an **autoscaling demo**, plus "something that could trigger the CloudWatch alarm being set by
      Route 53".
4. **Final request**:
   - rename the branch (drop `l2`);
   - write a proper README;
   - write these handoff files.

## What was built (and why each choice)
### All layers 2–5
- **Default VPC lookup**: `LookupRole` (named `lambda_execution_role`, managed policies only),
  `LookupFunction` (Python 3.12, inline code, `cfnresponse`), and `DefaultNetwork`
  (`Custom::DefaultNetwork`). The function returns `VpcId` and the first 2 default subnets sorted by AZ.
  On delete it just reports success. Lambda was the user's choice; the role name and the
  managed-policies-only rule come from the sandbox limits.
  The function's timeout is 10 seconds, the sandbox maximum (lowered from 30).
- Parameters `VpcId` / `SubnetIds` were removed; `ChefBucket` / `ChefArchiveKey` were added.
  l1 still takes `VpcId`; the script fills it in from a CLI lookup. l1 was deliberately left unchanged.
- Instance role: `AmazonS3ReadOnlyAccess` was added, so instances can download the policy archive.
- **UserData**:
  1. install `aws-cfn-bootstrap`;
  2. install Cinc 18 from `omnitruck.cinc.sh`, with **5 retries 15 s apart**, because the rpm lock
     is sometimes held at boot and that once broke a rolling update;
  3. write the Ohai EC2 hint;
  4. `aws s3 cp` the archive and extract it to `/opt/chef-policy`;
  5. `cinc-client -z`;
  6. `cfn-signal` with the exit code.
- **ASG `CreationPolicy`**: wait for 2 signals, 15-minute timeout.
### Layers 3–5
- **`UpdatePolicy: AutoScalingRollingUpdate`**: MinInstancesInService 1, MaxBatchSize 1,
  WaitOnResourceSignals, PauseTime PT15M, and processes suspended during the update. This is how a
  policy change reaches running instances: each new archive key changes the launch template, which
  replaces the instances one at a time.
- **`UptimeHealthCheck`** (`AWS::Route53::HealthCheck`):
  - HTTP to the ALB DNS name, port 80, path `/`, every 30 s, 3 failures;
  - `DependsOn: WebAutoScalingGroup`, because without it the check started before the instances were
    ready and raised a false alarm.
- **`UptimeAlarm`**: `AWS/Route53 HealthCheckStatus` Minimum < 1 for 2 × 60 s, missing data =
  notBreaching. On l4/l5 it emails through the SNS topic when `AlarmEmail` is set.
- Outputs: `VpcId`, `SubnetIds`, `UptimeHealthCheckId`, `UptimeAlarmName`.
### Layers 4–5
- Every alarm and the dashboard has `DeletionPolicy: Retain` and `UpdateReplacePolicy: Retain`, and no
  `AlarmName` / `DashboardName`, because the sandbox denies deleting them. Each carries a comment:
  remove the two lines in a normal account.
### Layer 5
- No other changes. The ASG has no `DesiredCapacity`, and `TargetRequestsPerInstance` defaults to 50.
### `chef/`
- `cookbooks/web` was generated with `cinc generate cookbook`. Removed from it: the nested `.git`,
  kitchen, test, compliance, CHANGELOG, LICENSE, and the cookbook-local Policyfile.
- The recipe has three resources:
  - `package 'httpd'`;
  - `service 'httpd'` (enable, start);
  - `template '/var/www/html/index.html'`, showing the message, the instance ID and the AZ (from Ohai `node['ec2']`).
- `policyfiles/web.rb`: run_list `web::default`, the cookbook from a local path, and the message
  `Configured by Cinc (Chef) from a Policyfile` (the attribute overrides the cookbook default).
- Files are commented for a reader new to Chef.
### `cf-templates/lab-stack.sh`
- Profile `sandbox`, region `us-east-1`.
- `chef`: `cinc update` if the lock exists, otherwise `cinc install`, then `cinc export --archive`.
  `install` alone ignores Policyfile edits; that was found the hard way.
- `up`: creates the bucket `lab-web-chef-<account>-<region>` if needed, uploads the newest archive to
  `policies/`, and passes the parameters.
- `destroy`: deletes the stack, then the bucket.
- Demo commands:
  - `watch`: every 20 s, desired / in-service / uptime-alarm state;
  - `load [min]`: 4 curl loops;
  - `outage`: suspends HealthCheck + ReplaceUnhealthy, then stops httpd over SSM;
  - `recover`: runs `cinc-client -z` over SSM, then resumes the processes.
- `ALARM_EMAIL` env var.

## What was tested (sandbox, us-east-1) and the results
- cfn-lint was clean on all templates.
- l2:
  - the lookup returned the default VPC and subnets in us-east-1a/b;
  - 2 SUCCESS signals;
  - the page showed the Policyfile message, instance ID and AZ.
- l3, deployed directly:
  - both instances served through the ALB;
  - Route 53 saw 200;
  - after the `DependsOn` fix, no false alarm.
- Rolling update (message changed, then `up 4`): instances replaced one at a time; 54 of 54 requests
  returned 200. One earlier run saw a single 502; it wasn't investigated.
- Autoscaling (l5, `load`): the group went 2 → 3 about 6 minutes after the load started. Scale-in wasn't
  waited for (about 15 minutes).
- `outage`: the site returned 502; the uptime alarm went to ALARM after about 3.5 minutes.
- `recover`: Cinc reported `start service service[httpd]`, 1/4 resources updated. The site returned 200
  at once, and the alarm went back to OK after about 3.5 minutes.
- `destroy`: succeeded after the Retain change (it had failed on alarm deletion before).

## Problems met, and their fixes
| Problem | Fix |
|---|---|
| CloudFormation denied in ap-southeast-2 | switched to us-east-1 |
| Lambda role pass denied | role named `lambda_execution_role`, `CAPABILITY_NAMED_IAM` |
| Inline role policy denied | managed policies only |
| Sandbox warning: Lambda timeout over 10 seconds | `Timeout: 10` (was 30) in l2–l5 |
| `cinc generate` made a nested git repo | deleted the nested `.git` |
| ERB comment containing `%>` broke the template | reworded the comment |
| False uptime alarm at stack creation | `DependsOn: WebAutoScalingGroup` on the health check |
| Cinc rpm install failed (rpm lock) during a rolling update → UPDATE_ROLLBACK_FAILED | retry loop in UserData. Recovered with `continue-update-rollback --resources-to-skip WebAutoScalingGroup` |
| Policyfile edit not applied | `chef` uses `cinc update` when the lock exists |
| `watch` died on a network blip | `\|\| echo "?"` on each call |
| `outage` undone by an instance still in its first Cinc run | comment: run it only when all instances are in service |
| `destroy` failed: DeleteAlarms / DeleteDashboards denied | Retain + generated names. Leftovers were cleaned with `--retain-resources` |

## Not done on purpose (don't add these unless asked)
- SSH or key pairs (Session Manager is enough).
- Changes to l1.
- A Chef server, Test Kitchen, InSpec, or Supermarket cookbooks.
- Running Cinc on a timer (drift correction): only suggested, not built.

## Ideas offered, not requested yet
- A systemd timer running `cinc-client -z` every 30 minutes, to show drift correction.
- A hardening recipe (sshd config, file permissions).
- Adding a community cookbook from Supermarket, to show Policyfile dependency pinning.
- Watching scale-in at layer 5.
- Looking into the single 502 seen during one rolling update.

## Branch state at handoff
- Branch `feat/cinc-policy` (renamed from `feat/cinc-policy-l2`), based on `main`. Commits:
  1. Layer 2: Cinc policy, default VPC lookup, sandbox region;
  2. Layers 3–5: Cinc policy, uptime check, rolling updates, demos;
  3. README + these handoff files.
- The stack was destroyed. Retained alarms from the tests stay in the sandbox until it is reset.

## Setting up a new workstation
1. `git fetch && git checkout feat/cinc-policy` (only once the branch has been pushed).
2. AWS CLI v2 with a `sandbox` profile holding the current sandbox keys.
3. Docker running. Pull the Cinc image: `docker pull cincproject/workstation`.
4. Git Bash on Windows. Optional: `pip install cfn-lint`.
5. From `cf-templates/`: `bash lab-stack.sh chef`, then `bash lab-stack.sh up 5`.
