variable "name_prefix" {
  description = "Resource name prefix (e.g. techstream-prod)."
  type        = string
}

variable "tag_key" {
  description = "Tag key used to scope DevOps Guru analysis (e.g. Project)."
  type        = string
  default     = "Project"
}

variable "tag_value" {
  description = "Tag value for the scoped resources (e.g. techstream)."
  type        = string
  default     = "techstream"
}
