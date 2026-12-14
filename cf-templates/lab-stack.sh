#!/bin/bash
# Helper for the web tier lab stack. Run it with bash from the labs folder.
#
#   bash lab-stack.sh up 1|2|3|4|5   deploy or update the stack to that layer
#   bash lab-stack.sh down 1|2|3|4   roll back to a lower layer (removes the resources of the layers above it)
#   bash lab-stack.sh destroy        delete the whole stack, everything in it and the cookbook bucket
#   bash lab-stack.sh status         show the stack status and its resources
#
# Why "down" works: CloudFormation compares the template you deploy with what the stack
# holds. Deploy a lower layer and every resource missing from it is deleted.
set -euo pipefail

STACK=lab-web
PROFILE=learn
REGION=us-east-1
DIR="$(cd "$(dirname "$0")" && pwd)"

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

cookbook_bucket() {
  local account
  account="$(aws sts get-caller-identity --query Account --output text --profile "$PROFILE")"
  # The AWS CLI on Windows ends lines with CRLF, so strip the carriage return.
  echo "$STACK-cookbooks-${account%$'\r'}-$REGION"
}

# Packs cookbooks/ and uploads it under a name taken from a hash of its contents.
upload_cookbook() {
  local bucket="$1" version="$2" archive
  if ! aws s3api head-bucket --bucket "$bucket" --profile "$PROFILE" --region "$REGION" >/dev/null 2>&1; then
    aws s3 mb "s3://$bucket" --profile "$PROFILE" --region "$REGION"
  fi
  archive="$(mktemp)"
  tar czf - -C "$DIR" cookbooks > "$archive"
  aws s3 cp - "s3://$bucket/web/$version.tar.gz" --profile "$PROFILE" --region "$REGION" < "$archive"
  rm -f "$archive"
}

# Looks up the default VPC, and its subnets in zones a and b, so that no account
# specific IDs are hard-coded. Zones a and b both offer t3 instances.
find_network() {
  VPC="$(aws ec2 describe-vpcs --filters Name=is-default,Values=true \
    --query "Vpcs[0].VpcId" --output text --profile "$PROFILE" --region "$REGION" | tr -d '\r')"
  SUBNETS="$(aws ec2 describe-subnets \
    --filters "Name=vpc-id,Values=$VPC" Name=default-for-az,Values=true "Name=availability-zone,Values=${REGION}a,${REGION}b" \
    --query "Subnets[].SubnetId" --output text --profile "$PROFILE" --region "$REGION" | tr -d '\r' | tr '\t' ',')"
  if [ "$VPC" = "None" ] || [ -z "$SUBNETS" ]; then
    echo "No default VPC or subnets found in $REGION." >&2
    exit 1
  fi
}

deploy_layer() {
  local layer="$1" file params
  file="$(template_for "$layer")"
  find_network
  # Layer 1 has no SubnetIds parameter. Passing a parameter the template lacks is an error.
  if [ "$layer" = "1" ]; then
    params="VpcId=$VPC"
  else
    params="VpcId=$VPC SubnetIds=$SUBNETS"
  fi
  if [ "$layer" = "5" ]; then
    local bucket version
    bucket="$(cookbook_bucket)"
    version="$(cd "$DIR" && find cookbooks -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -c1-12)"
    upload_cookbook "$bucket" "$version"
    params="$params CookbookBucket=$bucket CookbookVersion=$version"
  fi
  # $params is deliberately unquoted so it splits into separate Key=Value arguments.
  aws cloudformation deploy \
    --stack-name "$STACK" \
    --template-file "$DIR/$file" \
    --parameter-overrides $params \
    --capabilities CAPABILITY_IAM \
    --profile "$PROFILE" --region "$REGION"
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
    confirm "This DELETES the whole $STACK stack, every resource in it and the cookbook bucket."
    aws cloudformation delete-stack --stack-name "$STACK" --profile "$PROFILE" --region "$REGION"
    echo "Waiting for the deletion to finish..."
    aws cloudformation wait stack-delete-complete --stack-name "$STACK" --profile "$PROFILE" --region "$REGION"
    echo "Stack deleted."
    bucket="$(cookbook_bucket)"
    if aws s3api head-bucket --bucket "$bucket" --profile "$PROFILE" --region "$REGION" >/dev/null 2>&1; then
      aws s3 rb "s3://$bucket" --force --profile "$PROFILE" --region "$REGION"
    fi
    ;;
  status)
    aws cloudformation describe-stacks --stack-name "$STACK" \
      --query "Stacks[0].StackStatus" --output text --profile "$PROFILE" --region "$REGION"
    aws cloudformation list-stack-resources --stack-name "$STACK" \
      --query "StackResourceSummaries[].[LogicalResourceId,ResourceType,ResourceStatus]" \
      --output table --profile "$PROFILE" --region "$REGION"
    ;;
  *)
    echo "usage: bash lab-stack.sh up 1|2|3|4|5 | down 1|2|3|4 | destroy | status" >&2
    exit 1
    ;;
esac
