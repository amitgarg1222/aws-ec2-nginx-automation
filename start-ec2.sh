#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/config.sh"
source "$SCRIPT_DIR/state/deployment.env"

echo "Starting EC2: $INSTANCE_ID"

aws ec2 start-instances \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

aws ec2 wait instance-running \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

PUBLIC_IP=$(
    aws ec2 describe-instances \
        --region "$AWS_REGION" \
        --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].PublicIpAddress' \
        --output text
)

echo "EC2 is running."
echo "Current public IP: $PUBLIC_IP"
echo "Website: http://$PUBLIC_IP"
