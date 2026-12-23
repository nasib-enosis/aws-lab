#!/bin/bash
# Helper for the web tier lab stack. Run it with bash from the labs folder.
#
#   bash lab-stack.sh up 1|2|3       deploy or update the stack to that layer
#   bash lab-stack.sh down 1|2       roll back to a lower layer (removes the resources of the layers above it)
#   bash lab-stack.sh destroy        delete the whole stack and everything in it (and the Chef bucket)
#   bash lab-stack.sh status         show the stack status and its resources
#   bash lab-stack.sh outputs        show the stack outputs (IDs, URLs)
#   bash lab-stack.sh chef           build the Chef policy archive (Cinc in Docker) into chef/dist
#                                    (needed before every deploy: all layers use it)
#   bash lab-stack.sh apply          build the policy and run it on the running instances now (no new servers)
#   bash lab-stack.sh test           request each lab path and print the status and main headers
#   bash lab-stack.sh scale N        set the number of servers (2 or 3); new ones configure themselves
#
# Demos (layer 2 and up):
#   bash lab-stack.sh watch          every 20s: instance counts and the uptime alarm state
#   bash lab-stack.sh load [minutes] send steady traffic to the load balancer (default 10 minutes)
#   bash lab-stack.sh outage         stop Apache on every instance (Nginx stays up; raises the uptime alarm)
#   bash lab-stack.sh recover        run Cinc on every instance, which starts Apache again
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
    *) echo "layer must be 1, 2 or 3" >&2; exit 1 ;;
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

# Upload the newest policy archive and print its S3 key. The key is always the same
# (policies/web.tgz): servers started later download whatever was uploaded last.
upload_chef_archive() {
  local bucket="$1" archive key
  archive="$(ls -t "$CHEF_DIR"/dist/web-*.tgz 2>/dev/null | head -1 || true)"
  if [ -z "$archive" ]; then
    echo "No policy archive in chef/dist. Run: bash lab-stack.sh chef" >&2
    exit 1
  fi
  key="policies/web.tgz"
  if ! aws s3api head-bucket --bucket "$bucket" "${AWS_OPTS[@]}" >/dev/null 2>&1; then
    aws s3 mb "s3://$bucket" "${AWS_OPTS[@]}" >&2
  fi
  # "|| exit 1": this function runs inside $(...), where bash ignores set -e. Without it a
  # failed upload would go unnoticed and the servers would run the previous archive.
  aws s3 cp "$archive" "s3://$bucket/$key" "${AWS_OPTS[@]}" >&2 || exit 1
  echo "$key"
}

deploy_layer() {
  local layer="$1" file params=()
  file="$(template_for "$layer")"
  # Pass only the parameters the template declares. Passing one it lacks is an error.
  if grep -q "^  ChefArchiveKey:" "$DIR/$file"; then
    local bucket key
    bucket="$(chef_bucket)"
    key="$(upload_chef_archive "$bucket")"
    params+=("ChefBucket=$bucket" "ChefArchiveKey=$key")
  fi
  if [ -n "${ALARM_EMAIL:-}" ] && grep -q "^  AlarmEmail:" "$DIR/$file"; then
    params+=("AlarmEmail=$ALARM_EMAIL")
  fi
  # NAMED_IAM because every layer creates a role with a fixed name (lambda_execution_role).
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

# Run a shell script on every in-service instance through Session Manager
# (Run Command), wait for it, and print the last lines of each instance's output
# (5 unless a second argument says otherwise). The script is sent base64-encoded,
# so quotes and pipes in it need no escaping.
run_on_instances() {
  local ids cmd id b64
  ids="$(instance_ids)"
  b64="$(printf '%s' "$1" | base64 -w0)"
  cmd="$(aws ssm send-command --document-name AWS-RunShellScript --instance-ids $ids \
    --parameters "commands=[\"echo $b64 | base64 -d | bash\"]" \
    --query Command.CommandId --output text "${AWS_OPTS[@]}")"
  for id in $ids; do
    aws ssm wait command-executed --command-id "$cmd" --instance-id "$id" "${AWS_OPTS[@]}" || true
    echo "== $id"
    aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" \
      --query StandardOutputContent --output text "${AWS_OPTS[@]}" | tail -n "${2:-5}"
  done
}

# Build the policy archive with Cinc in Docker.
#   install: resolve the Policyfile into web.lock.json (exact cookbook versions).
#            If the lock file already exists, install only re-installs what it pins and
#            ignores edits to the Policyfile. update re-reads the Policyfile and rewrites
#            the lock, so edits (run list, attributes, cookbook changes) are picked up.
#   export:  pack the lock file and the cookbooks into one archive for the instances.
build_policy() {
  if [ -f "$CHEF_DIR/policyfiles/web.lock.json" ]; then
    cinc update policyfiles/web.rb
  else
    cinc install policyfiles/web.rb
  fi
  rm -rf "$CHEF_DIR/dist" && mkdir -p "$CHEF_DIR/dist"
  cinc export policyfiles/web.rb dist --archive
  ls -l "$CHEF_DIR/dist"
}

# The checks "test" makes, as a script that takes the site's base URL. It runs here
# (through the ALB) or on the instances (layer 1, no ALB yet).
TEST_SCRIPT='
base="$1"
check() {
  headers="$(curl -s -o /dev/null -D - "$base$1" | tr -d "\r")"
  status="$(echo "$headers" | head -1 | cut -d" " -f2)"
  extra="$(echo "$headers" | grep -iE "^(location|x-cache-status|x-request-id|expires|content-type):" \
    | sed "s/: /=/" | tr "\n" " ")"
  printf "%-22s %s  %s\n" "$1" "$status" "$extra"
}
for path in / / /api/info /old-page /old-api-info /removed-page /.env /.git/config \
            /wp-login.php /cgi-bin/test /.well-known/test /robots.txt /static/style.css; do
  check "$path"
done
echo "-- 30 requests at once (per-client limit: 5/s, bursts of 10, then 429):"
seq 30 | xargs -P 30 -I{} curl -s -o /dev/null -w "%{http_code}\n" "$base/" | sort | uniq -c
'

case "${1:-}" in
  up)
    deploy_layer "${2:?usage: up 1|2|3}"
    ;;
  down)
    layer="${2:?usage: down 1|2}"
    if [ "$layer" = "3" ]; then
      echo "Layer 3 is the top layer. Use: down 2 to remove it." >&2
      exit 1
    fi
    confirm "This rolls the stack back to layer $layer and DELETES the resources of every layer above it."
    deploy_layer "$layer"
    ;;
  destroy)
    # Alarms and the dashboard (layer 2 and up) are retained: the sandbox does not allow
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
    build_policy
    ;;
  apply)
    # Push a config change to the running servers, in place: build the archive, upload it,
    # and on each instance replace /opt/chef-policy with it and run Cinc. Cinc changes only
    # what differs (e.g. a new redirect: rewrite nginx.conf, reload Nginx; Apache untouched).
    # The output lists only what Cinc changed (resource, then what it did), then its summary
    # line, or the error. Servers started later download the same archive at boot.
    build_policy
    bucket="$(chef_bucket)"
    key="$(upload_chef_archive "$bucket")"
    run_on_instances "set -o pipefail
aws s3 cp s3://$bucket/$key /tmp/policy.tgz --region $REGION --quiet || exit 1
rm -rf /opt/chef-policy && mkdir -p /opt/chef-policy && tar -xzf /tmp/policy.tgz -C /opt/chef-policy
cd /opt/chef-policy && cinc-client -z 2>&1 | grep -E '^ +\\* |^ +- [a-zA-Z]|resources updated|FATAL|ERROR' \\
  | grep -vE 'up to date|selinux'" 60
    ;;
  test)
    url="$(output AppUrl 2>/dev/null || true)"
    if [ -n "$url" ] && [ "$url" != "None" ]; then
      echo "Through the load balancer: $url"
      bash -c "$TEST_SCRIPT" test "${url%/}"
    else
      echo "No load balancer yet (layer 1): testing on each instance, against Nginx on 127.0.0.1"
      run_on_instances "bash -c '$TEST_SCRIPT' test http://127.0.0.1" 40
    fi
    ;;
  scale)
    # Change the number of servers directly in the Auto Scaling group (between its min 2
    # and max 3). A new server runs the same user data: it installs Cinc, downloads
    # policies/web.tgz and configures itself; nothing is done by hand.
    n="${2:?usage: scale 2|3}"
    aws autoscaling set-desired-capacity --auto-scaling-group-name "$(asg_name)" \
      --desired-capacity "$n" "${AWS_OPTS[@]}"
    echo "Desired servers: $n. A new one is in service after about 3-4 minutes (use: watch)."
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
    # 4 parallel loops of plain curl requests, to see the traffic on the dashboard.
    minutes="${2:-10}"
    url="$(output AppUrl)"
    end=$(( $(date +%s) + minutes * 60 ))
    echo "Sending traffic to $url for $minutes minutes (Ctrl+C to stop)..."
    for _ in 1 2 3 4; do
      ( while [ "$(date +%s)" -lt "$end" ]; do curl -s -o /dev/null "$url"; done ) &
    done
    wait
    echo "Done."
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
    echo "usage: bash lab-stack.sh up 1|2|3 | down 1|2 | destroy | status | outputs | chef | apply | test | scale N | watch | load [minutes] | outage | recover" >&2
    exit 1
    ;;
esac
