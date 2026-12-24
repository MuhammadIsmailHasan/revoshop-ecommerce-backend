#!/usr/bin/env bash
set -euo pipefail
: "${INSTANCE_ID:?set INSTANCE_ID}" "${AWS_REGION:?set AWS_REGION}"

ORG=MuhammadIsmailHasan
BACKEND_REPO=revoshop-ecommerce-backend
FRONTEND_REPO=revoshop-ecommerce-frontend
ROLE=revoshop-github-deploy
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
PROVIDER="arn:aws:iam::$ACCOUNT:oidc-provider/token.actions.githubusercontent.com"

aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER" >/dev/null \
  || { echo "GitHub login provider not found in this AWS account"; exit 1; }

PROFILE_ARN=$(aws ec2 describe-instances --region "$AWS_REGION" --instance-ids "$INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].IamInstanceProfile.Arn' --output text)

for repo in revoshop-backend revoshop-frontend; do
  aws ecr describe-repositories --region "$AWS_REGION" --repository-names "$repo" >/dev/null 2>&1 \
    || aws ecr create-repository --region "$AWS_REGION" --repository-name "$repo" >/dev/null
  aws ecr put-lifecycle-policy --region "$AWS_REGION" --repository-name "$repo" --lifecycle-policy-text \
    '{"rules":[{"rulePriority":1,"selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":5},"action":{"type":"expire"}}]}' >/dev/null
done

TRUST=$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "$PROVIDER" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "token.actions.githubusercontent.com:aud": "sts.amazonaws.com" },
      "StringLike": { "token.actions.githubusercontent.com:sub": [
        "repo:$ORG/$BACKEND_REPO:environment:aws-production",
        "repo:$ORG@*/$BACKEND_REPO@*:environment:aws-production",
        "repo:$ORG/$FRONTEND_REPO:environment:aws-production",
        "repo:$ORG@*/$FRONTEND_REPO@*:environment:aws-production"
      ] }
    }
  }]
}
JSON
)
POLICY=$(cat <<JSON
{
  "Version": "2012-10-17",
  "Statement": [
    { "Effect": "Allow", "Action": "ecr:GetAuthorizationToken", "Resource": "*" },
    {
      "Effect": "Allow",
      "Action": [
        "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
        "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage"
      ],
      "Resource": "arn:aws:ecr:$AWS_REGION:$ACCOUNT:repository/revoshop-*"
    },
    {
      "Effect": "Allow",
      "Action": "ssm:SendCommand",
      "Resource": [
        "arn:aws:ec2:$AWS_REGION:$ACCOUNT:instance/$INSTANCE_ID",
        "arn:aws:ssm:$AWS_REGION::document/AWS-RunShellScript"
      ]
    },
    { "Effect": "Allow", "Action": "ssm:GetCommandInvocation", "Resource": "*" }
  ]
}
JSON
)

if aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
  aws iam update-assume-role-policy --role-name "$ROLE" --policy-document "$TRUST"
else
  aws iam create-role --role-name "$ROLE" --assume-role-policy-document "$TRUST" >/dev/null
fi
aws iam put-role-policy --role-name "$ROLE" --policy-name deploy --policy-document "$POLICY"

echo "AWS_ROLE_ARN=arn:aws:iam::$ACCOUNT:role/$ROLE"
echo "AWS_REGION=$AWS_REGION"
echo "EC2_INSTANCE_ID=$INSTANCE_ID"
echo "EC2 instance profile: $PROFILE_ARN"
