output "instance_id" {
  value = aws_instance.node.id
}

output "kubeconfig_param" {
  value = aws_ssm_parameter.kubeconfig.name
}

output "security_group_id" {
  value = aws_security_group.node.id
}
