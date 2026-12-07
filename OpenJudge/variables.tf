variable "allowed_http_cidr" {
  description = "IPv4 CIDR allowed to access the OpenJudge ALB"
  type        = string
  default     = "0.0.0.0/0"
}
