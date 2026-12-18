#!/bin/bash
# Helper for the web tier lab stack. Run it with bash from the labs folder.
#
#   bash lab-stack.sh up 1|2|3|4|5   deploy or update the stack to that layer
#   bash lab-stack.sh down 1|2|3|4   roll back to a lower layer (removes the resources of the layers above it)
#   bash lab-stack.sh destroy        delete the whole stack and everything in it (and the Chef bucket)
#   bash lab-stack.sh status         show the stack status and its resources
#   bash lab-stack.sh outputs        show the stack outputs (IDs, URLs)
#   bash lab-stack.sh chef           build the Chef policy archive (Cinc in Docker) into chef/dist
#
# Demos (layer 3 and up):
#   bash lab-stack.sh watch          every 20s: instance counts and the uptime alarm state
#   bash lab-stack.sh load [minutes] send steady traffic to the load balancer (default 10 minutes)
#   bash lab-stack.sh outage         stop Apache on every instance (raises the uptime alarm)
#   bash lab-stack.sh recover        run Cinc on every instance, which starts Apache again
#
# Set ALARM_EMAIL=you@example.com before "up 4" or "up 5" to get alarm emails.
#
# Why "down" works: CloudFormation compares the template you deploy with what the stack
# holds. Deploy a lower layer and every resource missing from it is deleted.
set -euo pipefail

STACK=lab-web
PROFILE=sandbox
# The sandbox only allows CloudFormation in us-east-1, us-east-2 and us-west-2.
REGION=us-east-1
DIR="$(cd "$(dirname "$0")" && pwd)"
CHEF_DIR="$DIR/../chef"
AWS_OPTS=(--profile "$PROFILE" --region "$REGION")

template_for() {
  case "$1" in
    1) echo web-tier.yaml ;;
    2) echo web-tier-l2.yaml ;;
    3) echo web-tier-l3.yaml ;;
    4) echo web-tier-l4.yaml ;;
    5) echo web-tier-l5.yaml ;;
    *) echo "layer must be 1, 2, 3, 4 or 5" >&2; exit 1 ;;
  esac
}

confirm() {
  read -r -p "$1 Type yes to continue: " answer
  if [ "$answer" != "yes" ]; then
    echo "Cancelled."
    exit 1
  fi
}

# The sandbox account changes every session, so the bucket name is built from it.
chef_bucket() {
  local account
  account="$(aws sts get-caller-identity --query Account --output text "${AWS_OPTS[@]}")"
  echo "lab-web-chef-$account-$REGION"
}

# Templates that still take VpcId / SubnetIds as parameters get them from a CLI lookup.
# Layer 2 looks them up itself, with a custom resource.
default_vpc() {
  aws ec2 describe-vpcs --filters Name=is-default,Values=true \
    --query "Vpcs[0].VpcId" --output text "${AWS_OPTS[@]}"
}
default_subnets() {
  aws ec2 describe-subnets --filters "Name=vpc-id,Values=$1" Name=default-for-az,Values=true \
    --query "sort_by(Subnets,&AvailabilityZone)[:2].SubnetId" --output text "${AWS_OPTS[@]}" | tr '\t' ','
}

# Upload the newest policy archive (if it is not there yet) and print its S3 key.
upload_chef_archive() {
  local bucket="$1" archive key
  archive="$(ls -t "$CHEF_DIR"/dist/web-*.tgz 2>/dev/null | head -1 || true)"
  if [ -z "$archive" ]; then
    echo "No policy archive in chef/dist. Run: bash lab-stack.sh chef" >&2
    exit 1
  fi
  key="policies/$(basename "$archive")"
  if ! aws s3api head-bucket --bucket "$bucket" "${AWS_OPTS[@]}" >/dev/null 2>&1; then
    aws s3 mb "s3://$bucket" "${AWS_OPTS[@]}" >&2
  fi
  aws s3 cp "$archive" "s3://$bucket/$key" "${AWS_OPTS[@]}" >&2
  echo "$key"
}

deploy_layer() {
  local layer="$1" file params=() vpc
  file="$(template_for "$layer")"
  # Pass only the parameters the template declares. Passing one it lacks is an error.
  if grep -q "^  VpcId:" "$DIR/$file"; then
    vpc="$(default_vpc)"
    params+=("VpcId=$vpc")
    if grep -q "^  SubnetIds:" "$DIR/$file"; then
      params+=("SubnetIds=$(default_subnets "$vpc")")
    fi
  fi
  if grep -q "^  ChefArchiveKey:" "$DIR/$file"; then
    local bucket key
    bucket="$(chef_bucket)"
    key="$(upload_chef_archive "$bucket")"
    params+=("ChefBucket=$bucket" "ChefArchiveKey=$key")
  fi
  if [ -n "${ALARM_EMAIL:-}" ] && grep -q "^  AlarmEmail:" "$DIR/$file"; then
    params+=("AlarmEmail=$ALARM_EMAIL")
  fi
  # NAMED_IAM because layer 2 creates a role with a fixed name (lambda_execution_role).
  aws cloudformation deploy \
    --stack-name "$STACK" \
    --template-file "$DIR/$file" \
    ${params[@]+--parameter-overrides "${params[@]}"} \
    --capabilities CAPABILITY_IAM CAPABILITY_NAMED_IAM \
    "${AWS_OPTS[@]}"
}

# Run a Cinc Workstation command in Docker, inside the chef folder.
# MSYS_NO_PATHCONV stops Git Bash from rewriting /chef into a Windows path.
cinc() {
  MSYS_NO_PATHCONV=1 docker run --rm -v "$(cd "$CHEF_DIR" && pwd -W 2>/dev/null || pwd):/chef" \
    -w /chef cincproject/workstation cinc "$@"
}

output() {
  aws cloudformation describe-stacks --stack-name "$STACK" \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text "${AWS_OPTS[@]}"
}

asg_name() { echo "$STACK-web-asg"; }

instance_ids() {
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$(asg_name)" \
    --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" \
    --output text "${AWS_OPTS[@]}"
}

# Run a shell command on every in-service instance through Session Manager
# (Run Command), wait for it, and print each instance's output.
run_on_instances() {
  local ids cmd id
  ids="$(instance_ids)"
  cmd="$(aws ssm send-command --document-name AWS-RunShellScript --instance-ids $ids \
    --parameters "commands=[\"$1\"]" --query Command.CommandId --output text "${AWS_OPTS[@]}")"
  for id in $ids; do
    aws ssm wait command-executed --command-id "$cmd" --instance-id "$id" "${AWS_OPTS[@]}" || true
    echo "== $id"
    aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
      --query StandardOutputContent --output text "${AWS_OPTS[@]}" | tail -5
  done
}

case "${1:-}" in
  up)
    deploy_layer "${2:?usage: up 1|2|3|4|5}"
    ;;
  down)
    layer="${2:?usage: down 1|2|3|4}"
    if [ "$layer" = "5" ]; then
      echo "Layer 5 is the top layer. Use: down 4 to remove it." >&2
      exit 1
    fi
    confirm "This rolls the stack back to layer $layer and DELETES the resources of every layer above it."
    deploy_layer "$layer"
    ;;
  destroy)
    # Alarms and the dashboard (layer 3 and up) are retained: the sandbox does not allow
    # deleting them. They are removed when the sandbox is reset.
    confirm "This DELETES the whole $STACK stack, every resource in it, and the Chef bucket."
    aws cloudformation delete-stack --stack-name "$STACK" "${AWS_OPTS[@]}"
    echo "Waiting for the deletion to finish..."
    aws cloudformation wait stack-delete-complete --stack-name "$STACK" "${AWS_OPTS[@]}"
    bucket="$(chef_bucket)"
    if aws s3api head-bucket --bucket "$bucket" "${AWS_OPTS[@]}" >/dev/null 2>&1; then
      aws s3 rb "s3://$bucket" --force "${AWS_OPTS[@]}"
    fi
    echo "Stack deleted."
    ;;
  status)
    aws cloudformation describe-stacks --stack-name "$STACK" \
      --query "Stacks[0].StackStatus" --output text "${AWS_OPTS[@]}"
    aws cloudformation list-stack-resources --stack-name "$STACK" \
      --query "StackResourceSummaries[].[LogicalResourceId,ResourceType,ResourceStatus]" \
      --output table "${AWS_OPTS[@]}"
    ;;
  outputs)
    # deploy never prints Outputs, so read them from the stack itself.
    aws cloudformation describe-stacks --stack-name "$STACK" \
      --query "Stacks[0].Outputs[].[OutputKey,OutputValue]" \
      --output table "${AWS_OPTS[@]}"
    ;;
  chef)
    # install: resolve the Policyfile into web.lock.json (exact cookbook versions).
    #          If the lock file already exists, install only re-installs what it pins and
    #          ignores edits to the Policyfile. update re-reads the Policyfile and rewrites
    #          the lock, so edits (run list, attributes, cookbook changes) are picked up.
    # export:  pack the lock file and the cookbooks into one archive for the instances.
    if [ -f "$CHEF_DIR/policyfiles/web.lock.json" ]; then
      cinc update policyfiles/web.rb
    else
      cinc install policyfiles/web.rb
    fi
    rm -rf "$CHEF_DIR/dist" && mkdir -p "$CHEF_DIR/dist"
    cinc export policyfiles/web.rb dist --archive
    ls -l "$CHEF_DIR/dist"
    ;;
  watch)
    # Ctrl+C to stop. "|| echo ?" keeps the loop alive when one call fails (network blip).
    # The alarm's name is generated by CloudFormation, so read it from the stack outputs.
    alarm_name="$(output UptimeAlarmName)"
    while true; do
      counts="$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$(asg_name)" \
        --query "AutoScalingGroups[0].[DesiredCapacity, length(Instances[?LifecycleState=='InService'])]" \
        --output text "${AWS_OPTS[@]}" 2>/dev/null || echo "? ?")"
      alarm="$(aws cloudwatch describe-alarms --alarm-names "$alarm_name" \
        --query "MetricAlarms[0].StateValue" --output text "${AWS_OPTS[@]}" 2>/dev/null || echo "?")"
      read -r desired inservice <<< "$counts"
      echo "$(date +%H:%M:%S)  desired=$desired  in-service=$inservice  uptime-alarm=$alarm"
      sleep 20
    done
    ;;
  load)
    # 4 parallel loops of plain curl requests. The layer 5 scaling policy aims for 50
    # requests per instance per minute, so this is far above it and the group scales out.
    minutes="${2:-10}"
    url="$(output AppUrl)"
    end=$(( $(date +%s) + minutes * 60 ))
    echo "Sending traffic to $url for $minutes minutes (Ctrl+C to stop)..."
    for _ in 1 2 3 4; do
      ( while [ "$(date +%s)" -lt "$end" ]; do curl -s -o /dev/null "$url"; done ) &
    done
    wait
    echo "Done. Scaling back in is deliberately slow (about 15 minutes)."
    ;;
  outage)
    # Run it when no instance is starting up: an instance still in its first Cinc run
    # would start Apache again right after this stops it.
    # Pause the Auto Scaling health checks first. Otherwise the group would replace the
    # "broken" instances within a minute and the site would heal before the alarm fires.
    aws autoscaling suspend-processes --auto-scaling-group-name "$(asg_name)" \
      --scaling-processes HealthCheck ReplaceUnhealthy "${AWS_OPTS[@]}"
    run_on_instances "systemctl stop httpd && echo httpd stopped"
    echo "Apache is stopped. The uptime alarm should go to ALARM in about 3-4 minutes (use: watch)."
    echo "Then run: bash lab-stack.sh recover"
    ;;
  recover)
    # Cinc compares the machine with the policy: the recipe says httpd must be running,
    # so it starts it. Nothing else differs, so nothing else changes.
    run_on_instances "cd /opt/chef-policy && cinc-client -z 2>&1 | grep -E 'start service|resources updated'"
    aws autoscaling resume-processes --auto-scaling-group-name "$(asg_name)" \
      --scaling-processes HealthCheck ReplaceUnhealthy "${AWS_OPTS[@]}"
    echo "Apache is back. The uptime alarm should return to OK in a few minutes."
    ;;
  *)
    echo "usage: bash lab-stack.sh up 1|2|3|4|5 | down 1|2|3|4 | destroy | status | outputs | chef | watch | load [minutes] | outage | recover" >&2
    exit 1
    ;;
esac
