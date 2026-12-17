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
    # export:  pack the lock file and the cookbooks into one archive for the instances.
    cinc install policyfiles/web.rb
    rm -rf "$CHEF_DIR/dist" && mkdir -p "$CHEF_DIR/dist"
    cinc export policyfiles/web.rb dist --archive
    ls -l "$CHEF_DIR/dist"
    ;;
  *)
    echo "usage: bash lab-stack.sh up 1|2|3|4|5 | down 1|2|3|4 | destroy | status | outputs | chef" >&2
    exit 1
    ;;
esac
