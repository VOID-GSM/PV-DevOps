data "aws_caller_identity" "current" {}

locals {
  project       = "pv"
  region        = "ap-northeast-2"
  name          = local.project
  instance_type = "t4g.small"
  account_id    = data.aws_caller_identity.current.account_id
  state_bucket  = "${local.project}-tfstate-${local.account_id}"
  webhook_param = "/${local.project}/alerts/DISCORD_WEBHOOK_URL"
  backend_ssm   = "/${local.project}/backend/"

  repos = {
    server = "VOID-GSM@253180703/PV-Server@1407002025"
    devops = "VOID-GSM@253180703/PV-DevOps@1409495652"
    web    = "VOID-GSM@253180703/PV-Web@1407001594"
  }
}

module "vpc" {
  source            = "./modules/vpc"
  name              = local.name
  availability_zone = "${local.region}a"
}

module "ecr" {
  source       = "./modules/ecr"
  repositories = ["${local.project}-backend"]
}

module "s3" {
  source = "./modules/s3"
  name   = local.name
  cors_allowed_origins = [
    "https://${module.cloudfront.domain_name}",
    "http://localhost:5173", # 로컬 프론트 개발용 (실사용자 생길 시 제거 예정)
  ]
}

module "ec2" {
  source            = "./modules/ec2"
  name              = local.name
  instance_type     = local.instance_type
  subnet_id         = module.vpc.public_subnet_id
  security_group_id = module.vpc.web_security_group_id
  ops_bucket        = module.s3.ops_bucket.name
  uploads_bucket    = module.s3.uploads_bucket.name
  ssm_path          = local.backend_ssm
}

module "iam" {
  source               = "./modules/iam"
  name                 = local.name
  github_repos         = values(local.repos)
  deploy_branches      = ["main", "develop"]
  ecr_repository_arns  = module.ecr.repository_arns
  ops_bucket           = module.s3.ops_bucket.name
  instance_arn         = module.ec2.instance_arn
  web_bucket_arn       = module.cloudfront.bucket_arn
  web_distribution_arn = module.cloudfront.distribution_arn
  infra_repo           = local.repos.devops
  state_bucket         = local.state_bucket
  deploy_document_arn  = module.ssm.deploy_document_arn
}

module "cloudfront" {
  source            = "./modules/cloudfront"
  name              = local.name
  api_origin_domain = module.ec2.public_dns
  uploads_bucket    = module.s3.uploads_bucket.name
}

module "backup" {
  source          = "./modules/backup"
  name            = local.name
  alarm_topic_arn = module.sns.topic_arn
}

# ---------- 알림 ----------

module "sns" {
  source                   = "./modules/sns"
  name                     = local.name
  subscriber_function_arn  = module.discord_notifier.function_arn
  subscriber_function_name = module.discord_notifier.function_name
}

module "discord_notifier" {
  source      = "./modules/lambda"
  name        = "${local.name}-discord-notifier"
  source_file = "${path.root}/functions/discord_notifier.py"
  environment = {
    WEBHOOK_PARAM = local.webhook_param
  }
  policy_statements = [{
    Effect   = "Allow"
    Action   = "ssm:GetParameter"
    Resource = "arn:aws:ssm:${local.region}:${local.account_id}:parameter${local.webhook_param}"
  }]
}

module "health_check" {
  source      = "./modules/lambda"
  name        = "${local.name}-health-check"
  source_file = "${path.root}/functions/health_check.py"
  timeout     = 30
  policy_statements = [{
    Effect    = "Allow"
    Action    = "cloudwatch:PutMetricData"
    Resource  = "*"
    Condition = { StringEquals = { "cloudwatch:namespace" = "PV/HealthCheck" } }
  }]
}

module "cloudwatch" {
  source                     = "./modules/cloudwatch"
  name                       = local.name
  instance_id                = module.ec2.instance_id
  alarm_topic_arn            = module.sns.topic_arn
  health_check_function_arn  = module.health_check.function_arn
  health_check_function_name = module.health_check.function_name
  health_check_targets = {
    api = "https://${module.cloudfront.domain_name}/api/actuator/health"
    web = "https://${module.cloudfront.domain_name}/"
  }
}

module "budgets" {
  source          = "./modules/budgets"
  name            = local.name
  alarm_topic_arn = module.sns.topic_arn
}

module "ssm" {
  source          = "./modules/ssm"
  name            = local.name
  ops_bucket      = module.s3.ops_bucket.name
  uploads_bucket  = module.s3.uploads_bucket.name
  log_group       = module.ec2.log_group_name
  instance_id     = module.ec2.instance_id
  alarm_topic_arn = module.sns.topic_arn
  ssm_path        = local.backend_ssm
}
