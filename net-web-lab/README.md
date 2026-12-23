# AWS networking lab: nginx and Apache with CloudFormation and Cinc

A two-zone network that shows VPC, subnets, routing, Internet and NAT gateways, security groups,
network ACLs, load balancers, DNS and Elastic IPs. One CloudFormation template provisions it, and
Cinc Policyfiles configure the web servers.

```text
You -> Internet Gateway -> public ALB -> nginx (app subnets)
                                          -> data.lab.internal (internal ALB) -> Apache (data subnets)
```

| Tier | Subnets | Way out |
|---|---|---|
| Public | 10.20.0.0/24, 10.20.1.0/24 | Internet Gateway |
| App (nginx) | 10.20.10.0/24, 10.20.11.0/24 | NAT Gateway and S3 endpoint |
| Data (Apache) | 10.20.20.0/24, 10.20.21.0/24 | S3 endpoint only |

## Cost warning

From the `compute` stage on, resources bill by the hour (roughly USD 0.20 per hour with defaults;
check current pricing). **Destroy the lab after every session.** Check your EC2 vCPU quota first:
the defaults use 8 vCPUs, and `EnableEipDemo=true` raises that to 12.

## 1. One-time setup (WSL Ubuntu)

Requires AWS CLI v2 with a configured profile, and `cfn-lint`.

Install Cinc Workstation (asks for your sudo password):

```bash
curl -L --proto-default https omnitruck.cinc.sh/install.sh | sudo bash -s -- -P cinc-workstation -v 26
chef-cli --version
```

## 2. Set variables (every new shell)

```bash
cd ~/aws-lab/net-web-lab
export LANG=C.UTF-8 LC_ALL=C.UTF-8   # Cinc expects a UTF-8 locale
export AWS_PROFILE=learn AWS_REGION=ap-southeast-2
export STACK=lab-net
export BUCKET=lab-net-artifacts-$(aws sts get-caller-identity --query Account --output text)-$AWS_REGION
export MY_IP=$(curl -s --proto-default https checkip.amazonaws.com)/32
```

Helper to keep the commands short:

```bash
deploy() { aws cloudformation deploy --stack-name "$STACK" --template-file network-web.yaml \
  --capabilities CAPABILITY_IAM --parameter-overrides MyIpCidr="$MY_IP" ArtifactBucket="$BUCKET" "$@"; }
```

Parameters you leave out of an update keep their previous values.

### Check the variables

Paste this after the two blocks above. It only reads; nothing is created and nothing bills.

```bash
printf '%s\n' "PROFILE=$AWS_PROFILE" "REGION=$AWS_REGION" "STACK=$STACK" "BUCKET=$BUCKET" "MY_IP=$MY_IP"
aws sts get-caller-identity --query Arn --output text
[[ $BUCKET =~ ^lab-net-artifacts-[0-9]{12}-$AWS_REGION$ ]] && echo "BUCKET ok" || echo "BUCKET wrong"
[[ $MY_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/32$ ]] && echo "MY_IP ok" || echo "MY_IP wrong"
type deploy >/dev/null 2>&1 && echo "deploy helper ok" || echo "deploy helper missing"
aws cloudformation validate-template --template-body file://network-web.yaml --query Description --output text
```

| Line | Good result | If not |
|---|---|---|
| Printed values | None are empty, `REGION=ap-southeast-2` | Run the variables block again |
| Caller identity | An ARN ending in your lab IAM user | Check the profile: `aws configure list --profile learn` |
| `BUCKET ok` | The account ID was read | The credentials failed, fix the line above first |
| `MY_IP ok` | Your public IPv4 with `/32` | Check your network, then run the `MY_IP` line again |
| `deploy helper ok` | The `deploy` function exists | Paste the helper block again |
| Template check | Prints the template description | Run from `~/aws-lab/net-web-lab` |

Variables and the helper last only for the current shell. If your public IP changes (VPN, new network),
set `MY_IP` again and run `deploy` to update the firewall rules.

## 3. Create the artifact bucket and upload Cinc client

The bucket is created outside the stack because its files must exist before servers boot.

```bash
aws s3 mb s3://$BUCKET
```

```bash
mkdir -p dist
META=$(curl -fsSL --proto-default https 'omnitruck.cinc.sh/stable/cinc/metadata?p=amazon&pv=2023&m=x86_64&v=19')
curl -fsSL -o dist/cinc.rpm "$(echo "$META" | awk '$1=="url"{print $2}')"
echo "$(echo "$META" | awk '$1=="sha256"{print $2}')  dist/cinc.rpm" | sha256sum -c
aws s3 cp dist/cinc.rpm s3://$BUCKET/cinc/cinc.rpm
```

Continue only if the checksum line says `OK`.

## 4. Build and upload the policies

```bash
export VERSION=1.0.0
chef-cli install chef/policies/nginx.rb
chef-cli install chef/policies/apache.rb
chef-cli install chef/policies/eip_demo.rb
```

This creates one `.lock.json` file next to each policy. Commit them.

```bash
for role in nginx apache eip_demo; do
  rm -rf dist/$role
  chef-cli export chef/policies/$role.rb dist/$role --archive
  aws s3api put-object --bucket $BUCKET --key policies/$role/$VERSION.tgz \
    --body dist/$role/$role-*.tgz --if-none-match '*'
done
```

`--if-none-match '*'` refuses to overwrite a version that is already uploaded.

## 5. Provision

Lint first:

```bash
cfn-lint network-web.yaml
```

Each stage adds to the one before it.

```bash
deploy BuildStage=network     # VPC, subnets, gateways, routes (no hourly cost)
```

```bash
deploy BuildStage=security    # security groups and network ACL (no hourly cost)
```

```bash
deploy BuildStage=compute     # NAT, servers. Plain servers: Cinc not applied yet
```

```bash
deploy BuildStage=full        # load balancers and private DNS
```

```bash
aws cloudformation describe-stacks --stack-name $STACK \
  --query "Stacks[0].Outputs[].[OutputKey,OutputValue]" --output table
```

Open `PublicUrl`. You should see "not configured yet". That is the **before setup** state.

## 6. Configure with Cinc (after setup)

```bash
deploy NginxPolicyVersion=1.0.0 ApachePolicyVersion=1.0.0
```

Servers are replaced one at a time (about 5 minutes each). Then refresh `PublicUrl` and `PublicUrl/app/`.

## 7. Test

Set the URL:

```bash
URL=$(aws cloudformation describe-stacks --stack-name $STACK \
  --query "Stacks[0].Outputs[?OutputKey=='PublicUrl'].OutputValue" --output text)
```

| Topic | Try this | Expected |
|---|---|---|
| Load balancing | `for i in 1 2 3 4 5 6; do curl -s $URL/ \| grep Instance; done` | Different instances and zones |
| Two tiers and DNS | `curl -s $URL/app/` | Apache page |
| Listener rules | `curl -s $URL/about` and `curl -sI $URL/old` | Fixed text, then a 302 |
| Default VPC | `aws ec2 describe-vpcs --filters Name=is-default,Values=true` | Compare its range and subnets |
| Stateless firewall | `deploy AllowOutboundEphemeral=false`, then `curl -m 10 $URL` | Times out. Set it back to `true` |
| NACL deny | `deploy BlockTestCidr=$MY_IP`, then `curl -m 10 $URL` | Times out. Clear with `deploy BlockTestCidr=""` |
| NAT per zone | `deploy NatPerAz=true` | Second NAT Gateway; app-b route moves to it |
| NLB and static IPs | `deploy EnableNlb=true`, then `curl <NlbAddressA>` | Same site through fixed addresses |
| Cross-zone | `deploy NginxCount=3 NlbCrossZone=false`, call each NLB address repeatedly | Uneven split; `true` evens it out |
| Elastic IP failover | See below (Cinc moves the address) | The same address answers from the standby |

### Elastic IP failover (done by Cinc)

Needs the `compute` or `full` stage, and the `eip_demo` policy uploaded (section 4).

```bash
deploy EnableEipDemo=true
output() { aws cloudformation describe-stacks --stack-name $STACK --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
PRIMARY=$(output DemoPrimaryId); STANDBY=$(output DemoStandbyId); ADDRESS=$(output DemoAddress)
takeover() { aws ssm send-command --document-name AWS-RunShellScript --instance-ids "$1" \
  --parameters "commands=['/opt/lab/run-eip-policy.sh ${2:-1.0.0}']" --query Command.CommandId --output text; }
```

Wait a few minutes for the servers to register with Session Manager. Until you run the policy,
the address is not attached to anything (the **before setup** state).

```bash
takeover $PRIMARY
```

```bash
curl -m 10 $ADDRESS     # primary's instance ID
```

Simulate a failure, then fail over:

```bash
aws ec2 stop-instances --instance-ids $PRIMARY
takeover $STANDBY
```

```bash
curl -m 10 $ADDRESS     # now the standby's instance ID
```

Fail back with `aws ec2 start-instances --instance-ids $PRIMARY`, wait until it is running, then
`takeover $PRIMARY`. Check a run with:

```bash
aws ssm get-command-invocation --command-id <id> --instance-id <instance-id> \
  --query "[Status,StandardOutputContent,StandardErrorContent]" --output text
```

This is a **manual** failover: nothing watches the primary for you. A server that loses the address
should get a new temporary public IP within a few minutes. If Session Manager cannot reach it, stop
and start it.

Target health:

```bash
aws elbv2 describe-target-health --target-group-arn <NginxTargetGroupArn or ApacheTargetGroupArn> \
  --query "TargetHealthDescriptions[].[Target.Id,TargetHealth.State]" --output table
```

## Who owns what

| Change | Owner | How |
|---|---|---|
| NACL, security groups, NAT, routes | CloudFormation | `deploy` with a parameter |
| NLB, static IPs, cross-zone | CloudFormation | `deploy` with a parameter |
| Elastic IP, demo servers, their permissions | CloudFormation | `deploy EnableEipDemo=true` |
| Which server holds the Elastic IP | **Cinc** (`eip_demo`) | `takeover <instance-id>` |
| nginx and Apache settings | **Cinc** (`nginx`, `apache`) | New policy version |

CloudFormation never attaches the demo address, so the two tools do not manage the same thing.

## 8. Version control

| State | Stack setting | Git tag |
|---|---|---|
| Before setup | `PolicyVersion=none` | `net-web-lab/v0.1.0` |
| After setup | `1.0.0` | `net-web-lab/v1.0.0` |
| Future change | `1.1.0` | `net-web-lab/v1.1.0` |

**Release a change** (nginx shown):

1. Edit the cookbook and raise `version` in its `metadata.rb`.
2. `chef-cli update chef/policies/nginx.rb` to refresh the lock file.
3. Export and upload as in step 4 with `VERSION=1.1.0` (for nginx only).
4. `deploy NginxPolicyVersion=1.1.0`, then check target health.
5. Commit the cookbook and lock file, then tag.

**Roll back:** `deploy NginxPolicyVersion=1.0.0`. The old archive is still in the bucket.

`eip_demo` has no stack parameter. Its version is the second argument: `takeover $STANDBY 1.1.0`.

The bucket is deleted when you destroy the lab. To restore a version later, check out its git tag,
export it again and upload it. The committed lock file pins the same cookbook versions.

## 9. Troubleshooting

Bootstrap log of any server, including the isolated Apache ones:

```bash
aws ec2 get-console-output --instance-id <instance-id> --latest --output text | tail -60
```

nginx servers also accept Session Manager (EC2 console, Connect). The log is `/var/log/lab-bootstrap.log`.
Apache servers have no Session Manager path because the data tier has no internet access.

## 10. Destroy

```bash
aws cloudformation delete-stack --stack-name $STACK
```

```bash
aws cloudformation wait stack-delete-complete --stack-name $STACK
```

```bash
aws s3 rb s3://$BUCKET --force
```

Check that nothing billable is left:

```bash
aws ec2 describe-nat-gateways --filter Name=state,Values=available --query "NatGateways[].NatGatewayId"
aws ec2 describe-addresses --query "Addresses[].PublicIp"
```

## Publishing to GitHub

After testing: review `git status`, commit, tag and push to `main`. Do not commit keys, account IDs
or anything in `dist/`.
