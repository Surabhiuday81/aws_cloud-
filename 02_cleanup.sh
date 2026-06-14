#!/bin/bash
set -euo pipefail

# ─────────────────────────────────────────────
# CLEANUP — removes all resources created by
# 01_setup_infra.sh. Reads state from infra_state.env
# ─────────────────────────────────────────────

STATE_FILE="infra_state.env"

if [ ! -f "$STATE_FILE" ]; then
  echo "ERROR: $STATE_FILE not found. Cannot determine which resources to delete."
  echo "Please provide it or delete resources manually via the AWS Console."
  exit 1
fi

# Load saved state
source "$STATE_FILE"

echo "=========================================="
echo " Spring Petclinic - AWS Resource Cleanup"
echo "=========================================="
echo " Region     : $REGION"
echo " Instance   : $INSTANCE_ID"
echo " VPC        : $VPC_ID"
echo ""
read -rp "Are you sure you want to delete ALL these resources? (yes/no): " CONFIRM
if [ "$CONFIRM" != "yes" ]; then
  echo "Aborted."
  exit 0
fi

# ─────────────────────────────────────────────
# 1. Terminate EC2 Instance
# ─────────────────────────────────────────────
echo "[1/8] Terminating EC2 Instance: $INSTANCE_ID ..."
aws ec2 terminate-instances \
  --region "$REGION" \
  --instance-ids "$INSTANCE_ID" > /dev/null
echo "  Waiting for instance to terminate (this may take ~1 min)..."
aws ec2 wait instance-terminated \
  --region "$REGION" \
  --instance-ids "$INSTANCE_ID"
echo "  Instance terminated."

# ─────────────────────────────────────────────
# 2. Delete ECR Repository (and all images in it)
# ─────────────────────────────────────────────
echo "[2/8] Deleting ECR Repository: $ECR_REPO_NAME ..."
aws ecr delete-repository \
  --region "$REGION" \
  --repository-name "$ECR_REPO_NAME" \
  --force > /dev/null
echo "  ECR repository deleted."

# ─────────────────────────────────────────────
# 3. Delete Security Group
# ─────────────────────────────────────────────
echo "[3/8] Deleting Security Group: $SG_ID ..."
aws ec2 delete-security-group \
  --region "$REGION" \
  --group-id "$SG_ID"
echo "  Security group deleted."

# ─────────────────────────────────────────────
# 4. Disassociate and Delete Route Table
# ─────────────────────────────────────────────
echo "[4/8] Cleaning up Route Table: $RT_ID ..."
# Find and remove subnet associations (skip main association)
ASSOC_IDS=$(aws ec2 describe-route-tables \
  --region "$REGION" \
  --route-table-ids "$RT_ID" \
  --query "RouteTables[0].Associations[?Main==\`false\`].RouteTableAssociationId" \
  --output text)
for ASSOC_ID in $ASSOC_IDS; do
  aws ec2 disassociate-route-table \
    --region "$REGION" \
    --association-id "$ASSOC_ID"
  echo "  Disassociated: $ASSOC_ID"
done
aws ec2 delete-route-table \
  --region "$REGION" \
  --route-table-id "$RT_ID"
echo "  Route table deleted."

# ─────────────────────────────────────────────
# 5. Delete Subnet
# ─────────────────────────────────────────────
echo "[5/8] Deleting Subnet: $SUBNET_ID ..."
aws ec2 delete-subnet \
  --region "$REGION" \
  --subnet-id "$SUBNET_ID"
echo "  Subnet deleted."

# ─────────────────────────────────────────────
# 6. Detach and Delete Internet Gateway
# ─────────────────────────────────────────────
echo "[6/8] Detaching Internet Gateway: $IGW_ID ..."
aws ec2 detach-internet-gateway \
  --region "$REGION" \
  --internet-gateway-id "$IGW_ID" \
  --vpc-id "$VPC_ID"
aws ec2 delete-internet-gateway \
  --region "$REGION" \
  --internet-gateway-id "$IGW_ID"
echo "  Internet gateway deleted."

# ─────────────────────────────────────────────
# 7. Delete VPC
# ─────────────────────────────────────────────
echo "[7/8] Deleting VPC: $VPC_ID ..."
aws ec2 delete-vpc \
  --region "$REGION" \
  --vpc-id "$VPC_ID"
echo "  VPC deleted."

# ─────────────────────────────────────────────
# 8. Delete Key Pair
# ─────────────────────────────────────────────
echo "[8/8] Deleting Key Pair: $KEY_NAME ..."
aws ec2 delete-key-pair \
  --region "$REGION" \
  --key-name "$KEY_NAME"
if [ -f "$KEY_FILE" ]; then
  rm -f "$KEY_FILE"
  echo "  Local key file removed: $KEY_FILE"
fi
echo "  Key pair deleted."

# ─────────────────────────────────────────────
# Remove state file
# ─────────────────────────────────────────────
rm -f "$STATE_FILE"

echo ""
echo "=========================================="
echo " All resources cleaned up successfully!"
echo "=========================================="
echo ""
echo " NOTE: IAM role/profile (EC2ECRReadOnlyRole)"
echo " was NOT deleted (may be shared). To remove:"
echo "   aws iam remove-role-from-instance-profile --instance-profile-name EC2ECRReadOnlyProfile --role-name EC2ECRReadOnlyRole"
echo "   aws iam detach-role-policy --role-name EC2ECRReadOnlyRole --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
echo "   aws iam delete-instance-profile --instance-profile-name EC2ECRReadOnlyProfile"
echo "   aws iam delete-role --role-name EC2ECRReadOnlyRole"
