variable "environments" {
  type = map(object({
    reviewer_teams = optional(list(string), [])
    reviewer_users = optional(list(string), [])
    deployment_branch_policy = optional(object({
      protected_branches     = bool
      custom_branch_policies = optional(bool)
    }))
    branch_patterns     = optional(list(string), [])
    tag_patterns        = optional(list(string), [])
    variables           = optional(map(string), {})
    secrets             = optional(map(string), {})
    wait_timer          = optional(number)
    prevent_self_review = optional(bool)
    can_admins_bypass   = optional(bool)
  }))
  default = {}
}

locals {
  required_team_slugs = toset(flatten([
    for env_name, env_config in var.environments : env_config.reviewer_teams
  ]))
  required_usernames = toset(flatten([
    for env_name, env_config in var.environments : env_config.reviewer_users
  ]))
  team_ids_by_slug = { for t in data.github_team.reviewers : t.slug => t.id }
  user_ids_by_name = { for u in data.github_user.user : u.username => u.id }
}

data "github_team" "reviewers" {
  for_each = local.required_team_slugs
  slug     = each.key
}

data "github_user" "user" {
  for_each = local.required_usernames
  username = each.key
}

resource "github_repository_environment" "this" {
  for_each            = var.environments
  repository          = github_repository.repository.name
  environment         = each.key
  wait_timer          = each.value.wait_timer
  prevent_self_review = each.value.prevent_self_review
  can_admins_bypass   = each.value.can_admins_bypass

  dynamic "reviewers" {
    for_each = length(each.value.reviewer_teams) > 0 || length(each.value.reviewer_users) > 0 ? [true] : []
    content {
      teams = [for slug in each.value.reviewer_teams : local.team_ids_by_slug[slug]]
      users = [for username in each.value.reviewer_users : local.user_ids_by_name[username]]
    }
  }

  dynamic "deployment_branch_policy" {
    for_each = each.value.deployment_branch_policy != null ? [each.value.deployment_branch_policy] : (length(each.value.branch_patterns) + length(each.value.tag_patterns) > 0 ? [{}] : [])
    content {
      protected_branches     = lookup(deployment_branch_policy.value, "protected_branches", false)
      custom_branch_policies = coalesce(lookup(deployment_branch_policy.value, "custom_branch_policies", null), length(each.value.branch_patterns) + length(each.value.tag_patterns) > 0)
    }
  }
}

resource "github_repository_environment_deployment_policy" "this" {
  for_each = merge([for envName, env in var.environments : merge([for bp in env.branch_patterns : { ("${envName}:${bp}") : {
    environment    = envName
    branch_pattern = bp
  } }]...)]...)
  depends_on     = [github_repository_environment.this]
  environment    = each.value.environment
  repository     = github_repository.repository.name
  branch_pattern = each.value.branch_pattern
}
moved {
  from = github_repository_deployment_branch_policy.this
  to   = github_repository_environment_deployment_policy.this
}

# A separate resource, so tag policies can never share an address with branch policies
resource "github_repository_environment_deployment_policy" "tag" {
  for_each = merge(
    [
      for envName, env in var.environments : merge(
        [
          for tp in env.tag_patterns : {
            ("${envName}:${tp}") : {
              environment = envName
              tag_pattern = tp
            }
          }
        ]...
      )
    ]...
  )
  depends_on  = [github_repository_environment.this]
  environment = each.value.environment
  repository  = github_repository.repository.name
  tag_pattern = each.value.tag_pattern
}

resource "github_actions_environment_variable" "this" {
  for_each = merge([for envName, env in var.environments : merge([for k, v in env.variables : { ("${envName}:${k}") : {
    environment = envName
    key         = k
    value       = v
  } }]...)]...)
  depends_on    = [github_repository_environment.this]
  variable_name = each.value.key
  environment   = each.value.environment
  value         = each.value.value
  repository    = github_repository.repository.name
}

resource "github_actions_environment_secret" "this" {
  for_each = merge([
    for envName, env in var.environments : {
      for k, v in env.secrets : "${envName}:${k}" => {
        environment = envName
        key         = k
        value       = v
      }
    }
  ]...)

  depends_on  = [github_repository_environment.this]
  secret_name = each.value.key
  environment = each.value.environment
  value       = each.value.value
  repository  = github_repository.repository.name
}
