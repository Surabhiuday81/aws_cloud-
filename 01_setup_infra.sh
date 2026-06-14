#!/bin/bash
set -euo pipefail

# ─────────────────────────────────────────────
# CONFIGURATION
# ─────────────────────────────────────────────
REGION="us-east-1"
OWNER="ukumar"
PROJECT="2026_internship_hyd"
KEY_NAME="petclinic-key"
KEY_FILE="${KEY_NAME}.pem"

VPC_CIDR="10.0.0.0/16"
SUBNET_CIDR="10.0.1.0/24"
AZ="${REGION}a"

ECR_REPO_NAME="spring-petclinic"
DOCKERHUB_IMAGE="uday6395/spring-petclinic"
EC2_INSTANCE_TYPE="t2.micro"
# Amazon Linux 2023 AMI (us-east-1) — update if needed
AMI_ID="ami-0c02fb55956c7d316"

# Output state file (used by cleanup script)
STATE_FILE="infra_state.env"

echo "=========================================="
echo " Spring Petclinic - AWS Infrastructure Setup"
echo "=========================================="
echo "Region  : $REGION"
echo "Owner   : $OWNER"
echo "Project : $PROJECT"
echo ""

# ─────────────────────────────────────────────
# HELPER: tag a resource
# ─────────────────────────────────────────────
tag_resource() {
  local resource_id="$1"
  local name="$2"
  aws ec2 create-tags --region "$REGION" \
    --resources "$resource_id" \
    --tags \
      Key=Name,Value="$name" \
      Key=Owner,Value="$OWNER" \
      Key=Project,Value="$PROJECT"
}

# ─────────────────────────────────────────────
# 1. KEY PAIR
# ─────────────────────────────────────────────
echo "[1/9] Creating EC2 Key Pair..."
if [ -f "$KEY_FILE" ]; then
  echo "  Key file $KEY_FILE already exists — skipping creation."
else
  aws ec2 create-key-pair \
    --region "$REGION" \
    --key-name "$KEY_NAME" \
    --query "KeyMaterial" \
    --output text > "$KEY_FILE"
  chmod 400 "$KEY_FILE"
  echo "  Key pair created: $KEY_FILE"
fi

# ─────────────────────────────────────────────
# 2. VPC
# ─────────────────────────────────────────────
echo "[2/9] Creating VPC..."
VPC_ID=$(aws ec2 create-vpc \
  --region "$REGION" \
  --cidr-block "$VPC_CIDR" \
  --query "Vpc.VpcId" \
  --output text)
tag_resource "$VPC_ID" "petclinic-vpc"
# Enable DNS hostnames (required for ECR endpoint resolution)
aws ec2 modify-vpc-attribute --region "$REGION" --vpc-id "$VPC_ID" --enable-dns-support
aws ec2 modify-vpc-attribute --region "$REGION" --vpc-id "$VPC_ID" --enable-dns-hostnames
echo "  VPC: $VPC_ID"

# ─────────────────────────────────────────────
# 3. INTERNET GATEWAY
# ─────────────────────────────────────────────
echo "[3/9] Creating Internet Gateway..."
IGW_ID=$(aws ec2 create-internet-gateway \
  --region "$REGION" \
  --query "InternetGateway.InternetGatewayId" \
  --output text)
tag_resource "$IGW_ID" "petclinic-igw"
aws ec2 attach-internet-gateway \
  --region "$REGION" \
  --internet-gateway-id "$IGW_ID" \
  --vpc-id "$VPC_ID"
echo "  IGW: $IGW_ID"

# ─────────────────────────────────────────────
# 4. PUBLIC SUBNET
# ─────────────────────────────────────────────
echo "[4/9] Creating Public Subnet..."
SUBNET_ID=$(aws ec2 create-subnet \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --cidr-block "$SUBNET_CIDR" \
  --availability-zone "$AZ" \
  --query "Subnet.SubnetId" \
  --output text)
tag_resource "$SUBNET_ID" "petclinic-subnet-public"
# Auto-assign public IPs to instances launched in this subnet
aws ec2 modify-subnet-attribute \
  --region "$REGION" \
  --subnet-id "$SUBNET_ID" \
  --map-public-ip-on-launch
echo "  Subnet: $SUBNET_ID"

# ─────────────────────────────────────────────
# 5. ROUTE TABLE (public)
# ─────────────────────────────────────────────
echo "[5/9] Configuring Route Table..."
RT_ID=$(aws ec2 create-route-table \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --query "RouteTable.RouteTableId" \
  --output text)
tag_resource "$RT_ID" "petclinic-rt-public"
aws ec2 create-route \
  --region "$REGION" \
  --route-table-id "$RT_ID" \
  --destination-cidr-block "0.0.0.0/0" \
  --gateway-id "$IGW_ID" > /dev/null
aws ec2 associate-route-table \
  --region "$REGION" \
  --route-table-id "$RT_ID" \
  --subnet-id "$SUBNET_ID" > /dev/null
echo "  Route Table: $RT_ID"

# ─────────────────────────────────────────────
# 6. SECURITY GROUP
# ─────────────────────────────────────────────
echo "[6/9] Creating Security Group..."
SG_ID=$(aws ec2 create-security-group \
  --region "$REGION" \
  --group-name "petclinic-sg" \
  --description "Spring Petclinic security group" \
  --vpc-id "$VPC_ID" \
  --query "GroupId" \
  --output text)
tag_resource "$SG_ID" "petclinic-sg"

# SSH access
aws ec2 authorize-security-group-ingress \
  --region "$REGION" \
  --group-id "$SG_ID" \
  --protocol tcp --port 22 --cidr "0.0.0.0/0"

# Spring Petclinic default port
aws ec2 authorize-security-group-ingress \
  --region "$REGION" \
  --group-id "$SG_ID" \
  --protocol tcp --port 8080 --cidr "0.0.0.0/0"

echo "  Security Group: $SG_ID (ports 22, 8080 open)"

# ─────────────────────────────────────────────
# 7. ECR REPOSITORY (private)
# ─────────────────────────────────────────────
echo "[7/9] Creating ECR Repository (private)..."
ECR_URI=$(aws ecr create-repository \
  --region "$REGION" \
  --repository-name "$ECR_REPO_NAME" \
  --image-scanning-configuration scanOnPush=true \
  --query "repository.repositoryUri" \
  --output text 2>/dev/null || \
  aws ecr describe-repositories \
    --region "$REGION" \
    --repository-names "$ECR_REPO_NAME" \
    --query "repositories[0].repositoryUri" \
    --output text)
echo "  ECR: $ECR_URI"

# ─────────────────────────────────────────────
# 8. PUSH IMAGE TO ECR
# ─────────────────────────────────────────────
echo "[8/9] Pushing image to ECR..."
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

echo "  Authenticating Docker to ECR..."
aws ecr get-login-password --region "$REGION" | \
  docker login --username AWS --password-stdin "$ECR_REGISTRY"

echo "  Pulling from Docker Hub: $DOCKERHUB_IMAGE..."
docker pull "$DOCKERHUB_IMAGE"

ECR_IMAGE="${ECR_URI}:latest"
echo "  Tagging as: $ECR_IMAGE"
docker tag "$DOCKERHUB_IMAGE" "$ECR_IMAGE"

echo "  Pushing to ECR..."
docker push "$ECR_IMAGE"
echo "  Image pushed: $ECR_IMAGE"

# ─────────────────────────────────────────────
# 9. EC2 INSTANCE
# ─────────────────────────────────────────────
echo "[9/9] Launching EC2 Instance..."

# User-data: install Docker, authenticate to ECR, pull & run container
USER_DATA=$(cat <<EOF
#!/bin/bash
set -e

# Install Docker
dnf update -y
dnf install -y docker
systemctl enable docker
systemctl start docker

# Install AWS CLI v2 (Amazon Linux 2023 ships with it, but ensure it's up to date)
dnf install -y aws-cli

# Authenticate to ECR and run the container
aws ecr get-login-password --region ${REGION} | \
  docker login --username AWS --password-stdin ${ECR_REGISTRY}

docker pull ${ECR_IMAGE}

docker run -d \
  --name spring-petclinic \
  --restart unless-stopped \
  -p 8080:8080 \
  ${ECR_IMAGE}
EOF
)

INSTANCE_ID=$(aws ec2 run-instances \
  --region "$REGION" \
  --image-id "$AMI_ID" \
  --instance-type "$EC2_INSTANCE_TYPE" \
  --key-name "$KEY_NAME" \
  --subnet-id "$SUBNET_ID" \
  --security-group-ids "$SG_ID" \
  --iam-instance-profile Name="EC2ECRReadOnlyProfile" \
  --user-data "$USER_DATA" \
  --tag-specifications \
    "ResourceType=instance,Tags=[{Key=Name,Value=petclinic-ec2},{Key=Owner,Value=${OWNER}},{Key=Project,Value=${PROJECT}}]" \
  --query "Instances[0].InstanceId" \
  --output text)

echo "  Instance ID: $INSTANCE_ID"
echo "  Waiting for instance to be running..."
aws ec2 wait instance-running --region "$REGION" --instance-ids "$INSTANCE_ID"

# Get public IP
PUBLIC_IP=$(aws ec2 describe-instances \
  --region "$REGION" \
  --instance-ids "$INSTANCE_ID" \
  --query "Reservations[0].Instances[0].PublicIpAddress" \
  --output text)

echo ""
echo "=========================================="
echo " Infrastructure created successfully!"
echo "=========================================="
echo " VPC ID       : $VPC_ID"
echo " Subnet ID    : $SUBNET_ID"
echo " IGW ID       : $IGW_ID"
echo " Security GRP : $SG_ID"
echo " ECR URI      : $ECR_URI"
echo " Instance ID  : $INSTANCE_ID"
echo " Public IP    : $PUBLIC_IP"
echo " Key File     : $KEY_FILE"
echo ""
echo " App will be available at (allow ~2-3 min for startup):"
echo "   http://${PUBLIC_IP}:8080"
echo ""
echo " SSH access:"
echo "   ssh -i ${KEY_FILE} ec2-user@${PUBLIC_IP}"
echo "=========================================="

# ─────────────────────────────────────────────
# SAVE STATE FOR CLEANUP SCRIPT
# ─────────────────────────────────────────────
cat > "$STATE_FILE" <<ENVEOF
REGION=${REGION}
VPC_ID=${VPC_ID}
SUBNET_ID=${SUBNET_ID}
IGW_ID=${IGW_ID}
RT_ID=${RT_ID}
SG_ID=${SG_ID}
ECR_REPO_NAME=${ECR_REPO_NAME}
INSTANCE_ID=${INSTANCE_ID}
KEY_NAME=${KEY_NAME}
KEY_FILE=${KEY_FILE}
ENVEOF

echo " State saved to: $STATE_FILE (used by cleanup script)"
