#!/bin/bash
# Helper for the web tier lab stack. Run it with bash from the labs folder.
#
#   bash lab-stack.sh up 1|2|3|4|5   deploy or update the stack to that layer
#   bash lab-stack.sh down 1|2|3|4   roll back to a lower layer (removes the resources of the layers above it)
#   bash lab-stack.sh destroy        delete the whole stack and everything in it
#   bash lab-stack.sh status         show the stack status and its resources
#   bash lab-stack.sh outputs        show the stack outputs (IDs, URLs)
#
# Why "down" works: CloudFormation compares the template you deploy with what the stack
# holds. Deploy a lower layer and every resource missing from it is deleted.
set -euo pipefail

STACK=lab-web
PROFILE=learn
REGION=ap-southeast-2
VPC=vpc-03b3500f6752a4df3
SUBNETS=subnet-0854d1c6f9ef65036,subnet-0cd3a40b628adb0be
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

deploy_layer() {
  local layer="$1" file params
  file="$(template_for "$layer")"
  # Layer 1 has no SubnetIds parameter. Passing a parameter the template lacks is an error.
  if [ "$layer" = "1" ]; then
    params="VpcId=$VPC"
  else
    params="VpcId=$VPC SubnetIds=$SUBNETS"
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
    confirm "This DELETES the whole $STACK stack and every resource in it."
    aws cloudformation delete-stack --stack-name "$STACK" --profile "$PROFILE" --region "$REGION"
    echo "Waiting for the deletion to finish..."
    aws cloudformation wait stack-delete-complete --stack-name "$STACK" --profile "$PROFILE" --region "$REGION"
    echo "Stack deleted."
    ;;
  status)
    aws cloudformation describe-stacks --stack-name "$STACK" \
      --query "Stacks[0].StackStatus" --output text --profile "$PROFILE" --region "$REGION"
    aws cloudformation list-stack-resources --stack-name "$STACK" \
      --query "StackResourceSummaries[].[LogicalResourceId,ResourceType,ResourceStatus]" \
      --output table --profile "$PROFILE" --region "$REGION"
    ;;
  outputs)
    # deploy never prints Outputs, so read them from the stack itself.
    aws cloudformation describe-stacks --stack-name "$STACK" \
      --query "Stacks[0].Outputs[].[OutputKey,OutputValue]" \
      --output table --profile "$PROFILE" --region "$REGION"
    ;;
  *)
    echo "usage: bash lab-stack.sh up 1|2|3|4|5 | down 1|2|3|4 | destroy | status | outputs" >&2
    exit 1
    ;;
esac
