#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=================================="
echo "AWS EC2 + Nginx Deployment"
echo "Region: ap-southeast-2"
echo "=================================="

echo ""
echo "STEP 1: Creating AWS network..."

bash "$SCRIPT_DIR/network.sh"

echo ""
echo "STEP 2: Creating EC2 and installing Nginx..."

bash "$SCRIPT_DIR/create-ec2.sh"

echo ""
echo "ALL DEPLOYMENT STEPS COMPLETED."
