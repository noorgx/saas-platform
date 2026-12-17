# AWS target for the platform. Fargate services behind an ALB, RDS Postgres (the RLS-enforced shared
# database), MSK Serverless for the event bus (Redpanda's role in the lab), and Secrets Manager for
# credentials. The ingest service scales independently of the control plane and the workers.
terraform {
  required_version = ">= 1.9"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.region
}

variable "region" { default = "eu-west-1" }
variable "name" { default = "saas" }
variable "image_tag" { default = "latest" }
variable "registry" { description = "ECR registry host, e.g. <acct>.dkr.ecr.eu-west-1.amazonaws.com" }

data "aws_availability_zones" "az" { state = "available" }

# ---------- network ----------
resource "aws_vpc" "v" {
  cidr_block           = "10.50.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = var.name }
}
resource "aws_internet_gateway" "igw" { vpc_id = aws_vpc.v.id }
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.v.id
  cidr_block              = "10.50.${count.index}.0/24"
  availability_zone       = data.aws_availability_zones.az.names[count.index]
  map_public_ip_on_launch = true
}
resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.v.id
  cidr_block        = "10.50.${count.index + 10}.0/24"
  availability_zone = data.aws_availability_zones.az.names[count.index]
}
resource "aws_eip" "nat" { domain = "vpc" }
resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id
}
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.v.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
}
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.v.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }
}
resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}
resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_security_group" "alb" {
  name   = "${var.name}-alb"
  vpc_id = aws_vpc.v.id
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "svc" {
  name   = "${var.name}-svc"
  vpc_id = aws_vpc.v.id
  ingress {
    from_port       = 0
    to_port         = 65535
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
    self            = true
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "data" {
  name   = "${var.name}-data"
  vpc_id = aws_vpc.v.id
  ingress {
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.svc.id]
  }
  ingress {
    from_port       = 9092
    to_port         = 9098
    protocol        = "tcp"
    security_groups = [aws_security_group.svc.id]
  }
}

# ---------- data: RDS Postgres (the RLS-enforced shared database) ----------
resource "random_password" "db" {
  length  = 24
  special = false
}
resource "aws_db_subnet_group" "db" {
  name       = "${var.name}-db"
  subnet_ids = aws_subnet.private[*].id
}
resource "aws_db_instance" "pg" {
  identifier                   = "${var.name}-pg"
  engine                       = "postgres"
  engine_version               = "18.0"
  instance_class               = "db.r6g.large"
  allocated_storage            = 100
  max_allocated_storage        = 1000
  storage_encrypted            = true
  multi_az                     = true
  db_name                      = "saas"
  username                     = "saas_admin"
  password                     = random_password.db.result
  db_subnet_group_name         = aws_db_subnet_group.db.name
  vpc_security_group_ids       = [aws_security_group.data.id]
  backup_retention_period      = 14
  performance_insights_enabled = true
  skip_final_snapshot          = true
}

# ---------- event bus: MSK Serverless (Redpanda's role) ----------
resource "aws_msk_serverless_cluster" "bus" {
  cluster_name = "${var.name}-bus"
  vpc_config {
    subnet_ids         = aws_subnet.private[*].id
    security_group_ids = [aws_security_group.data.id]
  }
  client_authentication {
    sasl {
      iam { enabled = true }
    }
  }
}

# ---------- secrets ----------
resource "aws_secretsmanager_secret" "db" { name = "${var.name}/db-password" }
resource "aws_secretsmanager_secret_version" "db" {
  secret_id     = aws_secretsmanager_secret.db.id
  secret_string = random_password.db.result
}
resource "aws_secretsmanager_secret" "app" { name = "${var.name}/app" }

# ---------- ECS Fargate ----------
resource "aws_ecs_cluster" "c" { name = var.name }
resource "aws_cloudwatch_log_group" "lg" {
  name              = "/ecs/${var.name}"
  retention_in_days = 30
}
resource "aws_iam_role" "exec" {
  name               = "${var.name}-exec"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}
resource "aws_iam_role_policy_attachment" "exec" {
  role       = aws_iam_role.exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}
resource "aws_iam_role" "task" {
  name               = "${var.name}-task"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}
resource "aws_iam_role_policy" "task" {
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task.json
}
data "aws_iam_policy_document" "task" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.db.arn, aws_secretsmanager_secret.app.arn]
  }
  statement {
    actions   = ["kafka-cluster:*"]
    resources = ["${aws_msk_serverless_cluster.bus.arn}*"]
  }
}

resource "aws_lb" "alb" {
  name               = "${var.name}-alb"
  load_balancer_type = "application"
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb.id]
}

locals {
  # Service name -> port, desired count, min/max for autoscaling, and whether the ALB routes to it.
  services = {
    ingest          = { port = 8080, cpu = 512, memory = 1024, min = 2, max = 20, path = "/v1/events" }
    "control-plane" = { port = 8080, cpu = 256, memory = 512, min = 2, max = 4, path = "/v1/*" }
    web             = { port = 3000, cpu = 256, memory = 512, min = 2, max = 4, path = "/*" }
    worker          = { port = 0, cpu = 256, memory = 512, min = 1, max = 4, path = "" }
  }
}

output "db_endpoint" { value = aws_db_instance.pg.address }
output "bus_bootstrap" { value = aws_msk_serverless_cluster.bus.bootstrap_brokers_sasl_iam }
output "alb_dns" { value = aws_lb.alb.dns_name }
