output "instance_profile_name" {
  value = aws_iam_instance_profile.instance.name
}

output "github_role_arn" {
  value = aws_iam_role.github.arn
}
