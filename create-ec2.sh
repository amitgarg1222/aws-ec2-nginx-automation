#!/bin/bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/config.sh"

STATE_FILE="$SCRIPT_DIR/state/deployment.env"
KEY_FILE="$SCRIPT_DIR/keys/${KEY_NAME}.pem"

if [[ ! -f "$STATE_FILE" ]]; then
    echo "ERROR: Network has not been created."
    echo "Run network.sh first."
    exit 1
fi

source "$STATE_FILE"

if [[ -f "$KEY_FILE" ]]; then
    echo "ERROR: Local private key already exists: $KEY_FILE"
    exit 1
fi

echo "Finding Ubuntu 24.04 AMI..."

AMI_ID=$(
    aws ec2 describe-images \
        --region "$AWS_REGION" \
        --owners 099720109477 \
        --filters \
            "Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*" \
            "Name=state,Values=available" \
            "Name=architecture,Values=x86_64" \
            "Name=virtualization-type,Values=hvm" \
            "Name=root-device-type,Values=ebs" \
        --query 'Images | sort_by(@, &CreationDate)[-1].ImageId' \
        --output text
)

if [[ -z "$AMI_ID" || "$AMI_ID" == "None" ]]; then
    echo "ERROR: Ubuntu AMI not found."
    exit 1
fi

echo "Ubuntu AMI: $AMI_ID"

# Detect SSH source IP.
if [[ "$SSH_CIDR" == "AUTO" ]]; then
    PUBLIC_IP=$(curl -4 -fsS https://checkip.amazonaws.com | tr -d '\r\n')
    SSH_CIDR="${PUBLIC_IP}/32"
fi

echo "SSH source: $SSH_CIDR"

# Create SSH key pair.
echo "Creating SSH key pair..."

aws ec2 create-key-pair \
    --region "$AWS_REGION" \
    --key-name "$KEY_NAME" \
    --query 'KeyMaterial' \
    --output text > "$KEY_FILE"

chmod 400 "$KEY_FILE"

echo "Private key saved: $KEY_FILE"

# Create security group.
echo "Creating security group..."

SG_ID=$(
    aws ec2 create-security-group \
        --region "$AWS_REGION" \
        --group-name "$SECURITY_GROUP_NAME" \
        --description "SSH and HTTP for Nginx" \
        --vpc-id "$VPC_ID" \
        --query 'GroupId' \
        --output text
)

aws ec2 create-tags \
    --region "$AWS_REGION" \
    --resources "$SG_ID" \
    --tags "Key=Name,Value=$SECURITY_GROUP_NAME"

# Allow SSH from your IP.
aws ec2 authorize-security-group-ingress \
    --region "$AWS_REGION" \
    --group-id "$SG_ID" \
    --protocol tcp \
    --port 22 \
    --cidr "$SSH_CIDR"

# Allow HTTP from the internet.
aws ec2 authorize-security-group-ingress \
    --region "$AWS_REGION" \
    --group-id "$SG_ID" \
    --protocol tcp \
    --port 80 \
    --cidr "0.0.0.0/0"

echo "Security group: $SG_ID"

# Launch EC2.
echo "Launching EC2..."

INSTANCE_ID=$(
    aws ec2 run-instances \
        --region "$AWS_REGION" \
        --image-id "$AMI_ID" \
        --instance-type "$INSTANCE_TYPE" \
        --key-name "$KEY_NAME" \
        --network-interfaces \
            "DeviceIndex=0,SubnetId=$SUBNET_ID,Groups=$SG_ID,AssociatePublicIpAddress=true" \
        --metadata-options "HttpEndpoint=enabled,HttpTokens=required" \
        --user-data "file://$SCRIPT_DIR/user-data.sh" \
        --tag-specifications \
            "ResourceType=instance,Tags=[{Key=Name,Value=$INSTANCE_NAME},{Key=Project,Value=EC2-Nginx-Automation}]" \
        --query 'Instances[0].InstanceId' \
        --output text
)

echo "Instance created: $INSTANCE_ID"

# Save generated values.
cat >> "$STATE_FILE" <<EOF
AMI_ID="$AMI_ID"
SG_ID="$SG_ID"
KEY_NAME="$KEY_NAME"
KEY_FILE="$KEY_FILE"
INSTANCE_ID="$INSTANCE_ID"
EOF

chmod 600 "$STATE_FILE"

echo "Waiting for instance to become running..."

aws ec2 wait instance-running \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

echo "Waiting for EC2 status checks..."

aws ec2 wait instance-status-ok \
    --region "$AWS_REGION" \
    --instance-ids "$INSTANCE_ID"

PUBLIC_IP=$(
    aws ec2 describe-instances \
        --region "$AWS_REGION" \
        --instance-ids "$INSTANCE_ID" \
        --query 'Reservations[0].Instances[0].PublicIpAddress' \
        --output text
)

cat >> "$STATE_FILE" <<EOF
PUBLIC_IP="$PUBLIC_IP"
EOF

echo "Waiting for Nginx..."

for attempt in $(seq 1 60); do
    if curl -fsS --connect-timeout 5 "http://$PUBLIC_IP" >/dev/null; then
        echo "=================================="
        echo "DEPLOYMENT COMPLETED"
        echo "=================================="
        echo "Instance: $INSTANCE_ID"
        echo "Public IP: $PUBLIC_IP"
        echo "Website: http://$PUBLIC_IP"
        echo "Private key: $KEY_FILE"
        exit 0
    fi

    echo "Waiting for Nginx: $attempt/60"
    sleep 10
done

echo "EC2 is running, but Nginx did not respond."
echo "Check /var/log/nginx-bootstrap.log on the instance."
exit 1
