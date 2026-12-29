#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/config.sh"

STATE_FILE="$SCRIPT_DIR/state/deployment.env"

if [[ ! -f "$STATE_FILE" ]]; then
    echo "ERROR: Deployment state not found."
    exit 1
fi

source "$STATE_FILE"

if [[ -z "${INSTANCE_ID:-}" ]]; then
    echo "ERROR: Instance ID not found."
    exit 1
fi

echo "Stopping EC2 instance: $INSTANCE_ID"

aws ec2 stop-instances \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

aws ec2 wait instance-stopped \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

echo "EC2 instance successfully stopped."
