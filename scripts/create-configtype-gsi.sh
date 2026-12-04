#!/bin/bash
# create-configtype-gsi.sh — Create GSI on amfa-configtable for efficient dispatcher queries
#
# This script creates a Global Secondary Index (configtype-index) on amfa-configtable
# so the AD Sync Dispatcher can use Query instead of Scan.
#
# The GSI uses configtype as PK and id as SK, allowing direct Query for
# all items with configtype = "adSyncConfig" without scanning the entire table.
#
# DynamoDB automatically backfills the GSI with existing data — no manual
# data migration needed.
#
# Usage:
#   ./scripts/create-configtype-gsi.sh [--profile <aws-profile>] --region <region>
#
# Example:
#   ./scripts/create-configtype-gsi.sh --profile waiveai --region us-east-1
#   ./scripts/create-configtype-gsi.sh --region us-east-1   # ambient credentials

set -euo pipefail

TABLE_NAME="amfa-configtable"
INDEX_NAME="configtype-index"
PROFILE=""
REGION=""

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --profile) PROFILE="$2"; shift 2 ;;
        --region)  REGION="$2"; shift 2 ;;
        *)         echo "Unknown option: $1"; exit 1 ;;
    esac
done

if [[ -z "$REGION" ]]; then
    echo "Usage: $0 [--profile <aws-profile>] --region <region>"
    exit 1
fi

AWS_OPTS="--region $REGION"
if [[ -n "$PROFILE" ]]; then
    AWS_OPTS="--profile $PROFILE --region $REGION"
fi

echo "=== Creating GSI '$INDEX_NAME' on '$TABLE_NAME' ==="
echo "  Profile: $PROFILE"
echo "  Region:  $REGION"
echo ""

# Check if GSI already exists
EXISTING_GSI=$(aws dynamodb describe-table --table-name "$TABLE_NAME" $AWS_OPTS \
    --query 'Table.GlobalSecondaryIndexes[?IndexName==`'"$INDEX_NAME"'`].IndexName' \
    --output text 2>/dev/null || echo "")

if [[ "$EXISTING_GSI" == "$INDEX_NAME" ]]; then
    echo "✅ GSI '$INDEX_NAME' already exists. Checking status..."
    STATUS=$(aws dynamodb describe-table --table-name "$TABLE_NAME" $AWS_OPTS \
        --query 'Table.GlobalSecondaryIndexes[?IndexName==`'"$INDEX_NAME"'`].IndexStatus' \
        --output text)
    echo "  Status: $STATUS"
    if [[ "$STATUS" == "ACTIVE" ]]; then
        echo "✅ GSI is ACTIVE. No action needed."
    else
        echo "⏳ GSI is $STATUS. Waiting for ACTIVE..."
    fi
else
    echo "Creating GSI..."
    aws dynamodb update-table \
        --table-name "$TABLE_NAME" \
        --attribute-definitions \
            AttributeName=configtype,AttributeType=S \
            AttributeName=id,AttributeType=S \
        --global-secondary-index-updates \
            "[{\"Create\":{\"IndexName\":\"$INDEX_NAME\",\"KeySchema\":[{\"AttributeName\":\"configtype\",\"KeyType\":\"HASH\"},{\"AttributeName\":\"id\",\"KeyType\":\"RANGE\"}],\"Projection\":{\"ProjectionType\":\"ALL\"}}}]" \
        $AWS_OPTS \
        --output text > /dev/null

    echo "✅ GSI creation initiated."
fi

# Wait for GSI to become ACTIVE
echo ""
echo "Waiting for GSI to become ACTIVE (this may take 1-5 minutes)..."
while true; do
    STATUS=$(aws dynamodb describe-table --table-name "$TABLE_NAME" $AWS_OPTS \
        --query 'Table.GlobalSecondaryIndexes[?IndexName==`'"$INDEX_NAME"'`].IndexStatus' \
        --output text 2>/dev/null || echo "CREATING")

    if [[ "$STATUS" == "ACTIVE" ]]; then
        echo "✅ GSI '$INDEX_NAME' is ACTIVE!"
        break
    fi

    echo "  Status: $STATUS — waiting 10s..."
    sleep 10
done

# Verify by querying
echo ""
echo "Verifying GSI with a test query (configtype = 'adSyncConfig')..."
RESULT=$(aws dynamodb query \
    --table-name "$TABLE_NAME" \
    --index-name "$INDEX_NAME" \
    --key-condition-expression "configtype = :ct" \
    --expression-attribute-values '{":ct":{"S":"adSyncConfig"}}' \
    --select COUNT \
    $AWS_OPTS \
    --query 'Count' --output text)

echo "✅ Query returned $RESULT items with configtype='adSyncConfig'"
echo ""
echo "=== GSI creation complete ==="
echo ""
echo "Next steps:"
echo "  1. Deploy updated ad-sync-dispatcher Lambda (uses Query instead of Scan)"
echo "  2. The dispatcher IAM policy has been updated to include GSI ARN"
