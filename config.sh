#!/bin/bash

# AWS
AWS_REGION="ap-southeast-2"

# EC2
INSTANCE_TYPE="t3.micro"
INSTANCE_NAME="nginx-automated-server"

# Networking
VPC_NAME="nginx-automation-vpc"
VPC_CIDR="10.20.0.0/16"

SUBNET_NAME="nginx-public-subnet"
SUBNET_CIDR="10.20.1.0/24"

# SSH key
KEY_NAME="nginx-automation-key"

# Security group
SECURITY_GROUP_NAME="nginx-automation-sg"

# Allow SSH only from your current public IP
SSH_CIDR="AUTO"

# Website
WEBSITE_TITLE="My AWS EC2 Website"

