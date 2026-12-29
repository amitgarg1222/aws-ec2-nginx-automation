#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/config.sh"

STATE_DIR="$SCRIPT_DIR/state"
STATE_FILE="$STATE_DIR/deployment.env"

mkdir -p "$STATE_DIR"

if [[ -f "$STATE_FILE" ]]; then
    echo "Deployment state already exists."
    echo "Inspect or clean up the existing deployment first."
    exit 1
fi

echo "Creating VPC in $AWS_REGION..."

VPC_ID=$(
    aws ec2 create-vpc \
        --region "$AWS_REGION" \
        --cidr-block "$VPC_CIDR" \
        --query 'Vpc.VpcId' \
        --output text
)

aws ec2 create-tags \
    --region "$AWS_REGION" \
    --resources "$VPC_ID" \
    --tags "Key=Name,Value=$VPC_NAME"

aws ec2 modify-vpc-attribute \
    --region "$AWS_REGION" \
    --vpc-id "$VPC_ID" \
    --enable-dns-support '{"Value":true}'

aws ec2 modify-vpc-attribute \
    --region "$AWS_REGION" \
    --vpc-id "$VPC_ID" \
    --enable-dns-hostnames '{"Value":true}'

echo "Created VPC: $VPC_ID"

echo "Creating public subnet..."

SUBNET_ID=$(
    aws ec2 create-subnet \
        --region "$AWS_REGION" \
        --vpc-id "$VPC_ID" \
        --cidr-block "$SUBNET_CIDR" \
        --query 'Subnet.SubnetId' \
        --output text
)

aws ec2 create-tags \
    --region "$AWS_REGION" \
    --resources "$SUBNET_ID" \
    --tags "Key=Name,Value=$SUBNET_NAME"

aws ec2 modify-subnet-attribute \
    --region "$AWS_REGION" \
    --subnet-id "$SUBNET_ID" \
    --map-public-ip-on-launch

echo "Created subnet: $SUBNET_ID"

echo "Creating Internet Gateway..."

IGW_ID=$(
    aws ec2 create-internet-gateway \
        --region "$AWS_REGION" \
        --query 'InternetGateway.InternetGatewayId' \
        --output text
)

aws ec2 create-tags \
    --region "$AWS_REGION" \
    --resources "$IGW_ID" \
    --tags "Key=Name,Value=${VPC_NAME}-igw"

aws ec2 attach-internet-gateway \
    --region "$AWS_REGION" \
    --internet-gateway-id "$IGW_ID" \
    --vpc-id "$VPC_ID"

echo "Created and attached Internet Gateway: $IGW_ID"

echo "Creating route table..."

ROUTE_TABLE_ID=$(
    aws ec2 create-route-table \
        --region "$AWS_REGION" \
        --vpc-id "$VPC_ID" \
        --query 'RouteTable.RouteTableId' \
        --output text
)

aws ec2 create-tags \
    --region "$AWS_REGION" \
    --resources "$ROUTE_TABLE_ID" \
    --tags "Key=Name,Value=${VPC_NAME}-public-rt"

aws ec2 create-route \
    --region "$AWS_REGION" \
    --route-table-id "$ROUTE_TABLE_ID" \
    --destination-cidr-block "0.0.0.0/0" \
    --gateway-id "$IGW_ID"

ASSOCIATION_ID=$(
    aws ec2 associate-route-table \
        --region "$AWS_REGION" \
        --route-table-id "$ROUTE_TABLE_ID" \
        --subnet-id "$SUBNET_ID" \
        --query 'AssociationId' \
        --output text
)

echo "Route table association: $ASSOCIATION_ID"

# Save generated resource IDs for other scripts.
cat > "$STATE_FILE" <<EOF
VPC_ID="$VPC_ID"
SUBNET_ID="$SUBNET_ID"
IGW_ID="$IGW_ID"
ROUTE_TABLE_ID="$ROUTE_TABLE_ID"
ASSOCIATION_ID="$ASSOCIATION_ID"
EOF

chmod 600 "$STATE_FILE"

echo "=================================="
echo "NETWORK CREATION COMPLETED"
echo "=================================="
echo "VPC:         $VPC_ID"
echo "Subnet:      $SUBNET_ID"
echo "Gateway:     $IGW_ID"
echo "Route table: $ROUTE_TABLE_ID"
