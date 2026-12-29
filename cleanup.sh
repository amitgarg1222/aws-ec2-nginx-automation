#!/bin/bash

set -Eeuo pipefail

# --------------------------------------------------
# PROJECT PATHS
# --------------------------------------------------

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STATE_FILE="$SCRIPT_DIR/state/deployment.env"

# --------------------------------------------------
# LOAD CONFIGURATION AND STATE
# --------------------------------------------------

if [[ ! -f "$SCRIPT_DIR/config.sh" ]]; then
    echo "ERROR: config.sh not found."
    exit 1
fi

source "$SCRIPT_DIR/config.sh"

if [[ ! -f "$STATE_FILE" ]]; then
    echo "ERROR: deployment state file not found."
    echo "Nothing can be cleaned up using this state."
    exit 1
fi

source "$STATE_FILE"

: "${AWS_REGION:?AWS_REGION is missing from config.sh}"

# --------------------------------------------------
# AWS CLI VALIDATION
# --------------------------------------------------

if ! command -v aws >/dev/null 2>&1; then
    echo "ERROR: AWS CLI is not installed."
    exit 1
fi

if ! aws sts get-caller-identity --region "$AWS_REGION" >/dev/null; then
    echo "ERROR: AWS authentication or permissions failed."
    exit 1
fi

# --------------------------------------------------
# CLEANUP STATUS
# --------------------------------------------------

FAILED=0

# aws_run:
#   0 = success or resource already absent
#   1 = actual error
#   2 = dependency violation (may be retried)

aws_run() {
    local description="$1"
    shift

    local error_file
    error_file="$(mktemp)"

    echo
    echo "$description"

    if "$@" 2>"$error_file"; then
        cat "$error_file" >&2
        rm -f "$error_file"
        echo "SUCCESS: $description"
        return 0
    fi

    local status=$?
    local error_message
    error_message="$(cat "$error_file")"

    rm -f "$error_file"

    if [[ "$error_message" == *"InvalidInstanceID.NotFound"* ||
          "$error_message" == *"InvalidGroup.NotFound"* ||
          "$error_message" == *"InvalidKeyPair.NotFound"* ||
          "$error_message" == *"InvalidSubnetID.NotFound"* ||
          "$error_message" == *"InvalidRouteTableID.NotFound"* ||
          "$error_message" == *"InvalidAssociationID.NotFound"* ||
          "$error_message" == *"InvalidInternetGatewayID.NotFound"* ||
          "$error_message" == *"InvalidVpcID.NotFound"* ]]; then

        echo "SKIPPED: Resource is already absent."
        return 0
    fi

    if [[ "$error_message" == *"DependencyViolation"* ]]; then
        echo "DEPENDENCY: $error_message"
        return 2
    fi

    echo "ERROR: $description"
    echo "$error_message"
    return 1
}

# --------------------------------------------------
# RETRY ONLY TEMPORARY DEPENDENCY VIOLATIONS
# --------------------------------------------------

retry_dependency() {
    local description="$1"
    shift

    local attempt
    local max_attempts=12

    for ((attempt=1; attempt<=max_attempts; attempt++)); do

        if aws_run "$description (attempt $attempt/$max_attempts)" "$@"; then
            return 0
        else
            local result=$?
        fi

        if [[ "$result" -ne 2 ]]; then
            return 1
        fi

        if [[ "$attempt" -lt "$max_attempts" ]]; then
            echo "Waiting 10 seconds for AWS dependencies..."
            sleep 10
        fi
    done

    echo "ERROR: Dependency did not clear after $max_attempts attempts."
    return 1
}

# --------------------------------------------------
# DISPLAY RESOURCES
# --------------------------------------------------

echo
echo "=========================================="
echo "AWS EC2 + NGINX CLEANUP"
echo "=========================================="
echo "Region: $AWS_REGION"
echo "=========================================="

echo
echo "Resources selected for cleanup:"
echo "EC2 Instance       : ${INSTANCE_ID:-Not recorded}"
echo "Security Group     : ${SG_ID:-Not recorded}"
echo "Key Pair           : ${KEY_NAME:-Not recorded}"
echo "Subnet             : ${SUBNET_ID:-Not recorded}"
echo "Route Table        : ${ROUTE_TABLE_ID:-Not recorded}"
echo "Internet Gateway   : ${IGW_ID:-Not recorded}"
echo "VPC                : ${VPC_ID:-Not recorded}"
echo "Local SSH Key      : ${KEY_FILE:-Not recorded}"

echo
echo "WARNING: This permanently deletes the selected resources."
echo "Type DELETE to continue:"

read -r confirmation

if [[ "$confirmation" != "DELETE" ]]; then
    echo "Cleanup cancelled."
    exit 0
fi

echo
echo "Starting cleanup..."

# --------------------------------------------------
# STEP 1: TERMINATE EC2
# --------------------------------------------------

if [[ -n "${INSTANCE_ID:-}" ]]; then

    if aws_run "Terminating EC2 instance" \
        aws ec2 terminate-instances \
        --region "$AWS_REGION" \
        --instance-ids "$INSTANCE_ID"; then

        aws_run "Waiting for EC2 termination" \
            aws ec2 wait instance-terminated \
            --region "$AWS_REGION" \
            --instance-ids "$INSTANCE_ID" || FAILED=1

    else
        FAILED=1
    fi

else
    echo "SKIPPED: No EC2 instance ID in state."
fi

# --------------------------------------------------
# STEP 2: DELETE SECURITY GROUP
# --------------------------------------------------

if [[ -n "${SG_ID:-}" ]]; then

    if ! retry_dependency "Deleting security group" \
        aws ec2 delete-security-group \
        --region "$AWS_REGION" \
        --group-id "$SG_ID"; then

        FAILED=1
    fi

else
    echo "SKIPPED: No security group ID in state."
fi

# --------------------------------------------------
# STEP 3: DELETE AWS KEY PAIR
# --------------------------------------------------

if [[ -n "${KEY_NAME:-}" ]]; then

    aws_run "Deleting AWS key pair" \
        aws ec2 delete-key-pair \
        --region "$AWS_REGION" \
        --key-name "$KEY_NAME" || FAILED=1

else
    echo "SKIPPED: No key pair name in state."
fi

# --------------------------------------------------
# STEP 4: DELETE SUBNET
# --------------------------------------------------

if [[ -n "${SUBNET_ID:-}" ]]; then

    aws_run "Deleting subnet" \
        aws ec2 delete-subnet \
        --region "$AWS_REGION" \
        --subnet-id "$SUBNET_ID" || FAILED=1

else
    echo "SKIPPED: No subnet ID in state."
fi

# --------------------------------------------------
# STEP 5: DISCOVER AND REMOVE ROUTE ASSOCIATIONS
# --------------------------------------------------

if [[ -n "${ROUTE_TABLE_ID:-}" ]]; then

    ASSOCIATIONS=""

    error_file="$(mktemp)"

    if ASSOCIATIONS=$(aws ec2 describe-route-tables \
        --region "$AWS_REGION" \
        --route-table-ids "$ROUTE_TABLE_ID" \
        --query 'RouteTables[0].Associations[?Main==`false`].RouteTableAssociationId' \
        --output text 2>"$error_file"); then

        rm -f "$error_file"

        if [[ -n "$ASSOCIATIONS" && "$ASSOCIATIONS" != "None" ]]; then

            while IFS= read -r association_id; do

                [[ -z "$association_id" || "$association_id" == "None" ]] && continue

                aws_run "Disassociating route table association $association_id" \
                    aws ec2 disassociate-route-table \
                    --region "$AWS_REGION" \
                    --association-id "$association_id" || FAILED=1

            done < <(printf '%s\n' "$ASSOCIATIONS" | tr '\t' '\n')

        else
            echo "No remaining non-main route table associations."
        fi

    else

        error_message="$(cat "$error_file")"
        rm -f "$error_file"

        if [[ "$error_message" == *"InvalidRouteTableID.NotFound"* ]]; then
            echo "SKIPPED: Route table is already absent."
        else
            echo "ERROR: Could not inspect route table."
            echo "$error_message"
            FAILED=1
        fi
    fi

else
    echo "SKIPPED: No route table ID in state."
fi

# --------------------------------------------------
# STEP 6: DELETE CUSTOM ROUTE TABLE
# --------------------------------------------------

if [[ -n "${ROUTE_TABLE_ID:-}" ]]; then

    aws_run "Deleting custom route table" \
        aws ec2 delete-route-table \
        --region "$AWS_REGION" \
        --route-table-id "$ROUTE_TABLE_ID" || FAILED=1

fi

# --------------------------------------------------
# STEP 7: DETACH INTERNET GATEWAY
# --------------------------------------------------

if [[ -n "${IGW_ID:-}" && -n "${VPC_ID:-}" ]]; then

    ATTACHED_VPCS=""

    error_file="$(mktemp)"

    if ATTACHED_VPCS=$(aws ec2 describe-internet-gateways \
        --region "$AWS_REGION" \
        --internet-gateway-ids "$IGW_ID" \
        --query 'InternetGateways[0].Attachments[].VpcId' \
        --output text 2>"$error_file"); then

        rm -f "$error_file"

        if [[ -n "$ATTACHED_VPCS" && "$ATTACHED_VPCS" != "None" ]]; then

            while IFS= read -r attached_vpc; do

                [[ -z "$attached_vpc" || "$attached_vpc" == "None" ]] && continue

                aws_run "Detaching Internet Gateway from $attached_vpc" \
                    aws ec2 detach-internet-gateway \
                    --region "$AWS_REGION" \
                    --internet-gateway-id "$IGW_ID" \
                    --vpc-id "$attached_vpc" || FAILED=1

            done < <(printf '%s\n' "$ATTACHED_VPCS" | tr '\t' '\n')

        else
            echo "Internet Gateway is already detached."
        fi

    else

        error_message="$(cat "$error_file")"
        rm -f "$error_file"

        if [[ "$error_message" == *"InvalidInternetGatewayID.NotFound"* ]]; then
            echo "SKIPPED: Internet Gateway is already absent."
        else
            echo "ERROR: Could not inspect Internet Gateway."
            echo "$error_message"
            FAILED=1
        fi
    fi

fi

# --------------------------------------------------
# STEP 8: DELETE INTERNET GATEWAY
# --------------------------------------------------

if [[ -n "${IGW_ID:-}" ]]; then

    aws_run "Deleting Internet Gateway" \
        aws ec2 delete-internet-gateway \
        --region "$AWS_REGION" \
        --internet-gateway-id "$IGW_ID" || FAILED=1

fi

# --------------------------------------------------
# STEP 9: DELETE VPC
# --------------------------------------------------

if [[ -n "${VPC_ID:-}" ]]; then

    aws_run "Deleting VPC" \
        aws ec2 delete-vpc \
        --region "$AWS_REGION" \
        --vpc-id "$VPC_ID" || FAILED=1

fi

# --------------------------------------------------
# STEP 10: FINAL RESULT
# --------------------------------------------------

echo
echo "=========================================="

if [[ "$FAILED" -ne 0 ]]; then

    echo "CLEANUP INCOMPLETE"
    echo "=========================================="
    echo "One or more operations failed."
    echo "The state file has been preserved."
    echo "Resolve the reported errors and run cleanup again."
    exit 1

fi

# --------------------------------------------------
# REMOVE LOCAL PRIVATE KEY
# --------------------------------------------------

if [[ -n "${KEY_FILE:-}" ]]; then

    if [[ "$KEY_FILE" = /* ]]; then
        LOCAL_KEY="$KEY_FILE"
    else
        LOCAL_KEY="$SCRIPT_DIR/$KEY_FILE"
    fi

    # Only remove a key inside this project's keys directory.
    case "$LOCAL_KEY" in
        "$SCRIPT_DIR"/keys/*)

            if [[ -f "$LOCAL_KEY" ]]; then
                rm -f -- "$LOCAL_KEY"
                echo "Local SSH key deleted."
            else
                echo "Local SSH key already absent."
            fi
            ;;

        *)
            echo "WARNING: Key path is outside the project keys directory."
            echo "Not deleting: $LOCAL_KEY"
            FAILED=1
            ;;
    esac

fi

if [[ "$FAILED" -ne 0 ]]; then
    echo "CLEANUP INCOMPLETE: Local key path needs inspection."
    exit 1
fi

# --------------------------------------------------
# REMOVE STATE FILE ONLY AFTER CLEANUP
# --------------------------------------------------

rm -f "$STATE_FILE"

echo "Deployment state file deleted."

echo
echo "=========================================="
echo "CLEANUP COMMANDS COMPLETED"
echo "=========================================="
echo "Run independent AWS verification before considering cleanup complete."
