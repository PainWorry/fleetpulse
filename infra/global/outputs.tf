output "ci_role_arn" {
  value = aws_iam_role.ci.arn
}

output "ecr_registry" {
  value = split("/", aws_ecr_repository.svc["processor"].repository_url)[0]
}

output "ecr_repo_arns" {
  value = [for r in aws_ecr_repository.svc : r.arn]
}
