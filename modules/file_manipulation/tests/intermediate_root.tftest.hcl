variables {
  vcs_type                       = "local"
  use_self_hosted_agents_runners = null
  resource_names = {
    unique_postfix                                  = "test"
    time_stamp                                      = "20260101000000"
    time_stamp_formatted                            = "2026-01-01T00:00:00Z"
    version_control_system_repository               = "repo"
    version_control_system_repository_templates     = "templates"
    version_control_system_environment_plan         = "plan"
    version_control_system_environment_apply        = "apply"
    version_control_system_variable_group           = "variables"
    version_control_system_service_connection_plan  = "plan"
    version_control_system_service_connection_apply = "apply"
  }
  files                                  = {}
  use_separate_repository_for_templates  = null
  iac_type                               = "terraform"
  bicep_config_file_path                 = "bicep-config.json"
  starter_module_name                    = "test"
  project_or_organization_name           = null
  root_module_folder_relative_path       = "."
  on_demand_folder_repository            = ""
  on_demand_folder_artifact_name         = ""
  bicep_parameters_file_path             = "bicep-parameters.json"
  ci_template_file_name                  = null
  cd_template_file_name                  = null
  pipeline_target_folder_name            = "scripts"
  agent_pool_or_runner_configuration     = null
  pipeline_files_directory_path          = null
  pipeline_template_files_directory_path = null
  concurrency_value                      = null
}

run "existing_tenant_root_disables_creation" {
  command = plan

  variables {
    module_folder_path               = "tests/fixtures/existing"
    terraform_architecture_file_path = "architecture.yaml"
  }

  assert {
    condition     = output.intermediate_root_management_group_exists == true
    error_message = "An existing top-level management group must set creation disabled."
  }

  assert {
    condition     = output.intermediate_root_management_group_id == "tenant-root-id"
    error_message = "The existing top-level management group ID must remain the downstream intermediate-root scope."
  }
}

run "missing_intermediate_root_preserves_creation" {
  command = plan

  variables {
    module_folder_path               = "tests/fixtures/missing"
    terraform_architecture_file_path = "architecture.yaml"
  }

  assert {
    condition     = output.intermediate_root_management_group_exists == false
    error_message = "A top-level management group with exists false or omitted must preserve creation behavior."
  }

  assert {
    condition     = output.intermediate_root_management_group_id == "intermediate-root"
    error_message = "The missing intermediate-root ID must remain the downstream scope."
  }
}

run "omitted_exists_preserves_creation" {
  command = plan

  variables {
    module_folder_path               = "tests/fixtures/missing"
    terraform_architecture_file_path = "architecture-omitted.yaml"
  }

  assert {
    condition     = output.intermediate_root_management_group_exists == false
    error_message = "An omitted exists flag must preserve creation behavior."
  }
}

run "configured_parent_is_not_created_when_exists_is_omitted" {
  command = plan

  variables {
    module_folder_path               = "tests/fixtures/missing"
    terraform_architecture_file_path = "architecture-omitted.yaml"
    root_parent_management_group_id  = "INTERMEDIATE-ROOT"
  }

  assert {
    condition     = output.intermediate_root_management_group_exists
    error_message = "An architecture root matching the configured parent must be treated as existing."
  }
}

run "tenant_root_is_not_created_when_exists_is_false" {
  command = plan

  variables {
    module_folder_path               = "tests/fixtures/missing"
    terraform_architecture_file_path = "architecture.yaml"
    tenant_root_management_group_id  = "INTERMEDIATE-ROOT"
  }

  assert {
    condition     = output.intermediate_root_management_group_exists
    error_message = "An architecture root matching the tenant root must be treated as existing."
  }
}
