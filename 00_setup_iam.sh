#!/bin/bash
set -euo pipefail

# ─────────────────────────────────────────────
# Creates an IAM Role + Instance Profile so
# the EC2 instance can pull images from ECR
# without hardcoded credentials.
# Run this ONCE before 01_setup_infra.sh
# ─────────────────────────────────────────────

ROLE_NAME="EC2ECRReadOnlyRole"
PROFILE_NAME="EC2ECRReadOnlyProfile"
POLICY_ARN="arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"

echo "=========================================="
echo " IAM Role Setup for EC2 → ECR access"
echo "=========================================="

# Check if role already exists
if aws iam get-role --role-name "$ROLE_NAME" &>/dev/null; then
  echo "  Role '$ROLE_NAME' already exists — skipping creation."
else
  echo "  Creating IAM Role: $ROLE_NAME ..."
  aws iam create-role \
    --role-name "$ROLE_NAME" \
    --assume-role-policy-document '{
      "Version": "2012-10-17",
      "Statement": [{
        "Effect": "Allow",
        "Principal": { "Service": "ec2.amazonaws.com" },
        "Action": "sts:AssumeRole"
      }]
    }' > /dev/null

  echo "  Attaching ECR ReadOnly policy..."
  aws iam attach-role-policy \
    --role-name "$ROLE_NAME" \
    --policy-arn "$POLICY_ARN"

  echo "  Role created and policy attached."
fi

# Check if instance profile already exists
if aws iam get-instance-profile --instance-profile-name "$PROFILE_NAME" &>/dev/null; then
  echo "  Instance Profile '$PROFILE_NAME' already exists — skipping."
else
  echo "  Creating Instance Profile: $PROFILE_NAME ..."
  aws iam create-instance-profile \
    --instance-profile-name "$PROFILE_NAME" > /dev/null

  echo "  Adding role to instance profile..."
  aws iam add-role-to-instance-profile \
    --instance-profile-name "$PROFILE_NAME" \
    --role-name "$ROLE_NAME"

  echo "  Waiting for profile to propagate (10s)..."
  sleep 10
fi

echo ""
echo "=========================================="
echo " IAM setup complete!"
echo " Instance Profile: $PROFILE_NAME"
echo " (This is referenced in 01_setup_infra.sh)"
echo "=========================================="
