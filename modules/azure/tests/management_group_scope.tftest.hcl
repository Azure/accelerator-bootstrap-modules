mock_provider "azurerm" {
  mock_data "azurerm_management_group" {
    defaults = {
      id = "/providers/Microsoft.Management/managementGroups/existing-root"
    }
  }
  mock_data "azurerm_subscription" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000002"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      principal_id = "00000000-0000-0000-0000-000000000001"
    }
  }
}
mock_provider "azapi" {}
mock_provider "http" {}

override_module {
  target = module.regions
  outputs = {
    regions_by_name = [{ name = "eastus", display_name = "East US", zones = ["1"] }]
  }
}

variables {
  azure_location                                  = "eastus"
  user_assigned_managed_identities                = { plan = "test-identity" }
  resource_group_identity_name                    = "test-identity-rg"
  resource_group_state_name                       = "test-state-rg"
  storage_account_name                            = "teststorageaccount"
  storage_container_name                          = "test-state"
  create_storage_account                          = false
  use_private_networking                          = false
  use_self_hosted_agents                          = false
  target_subscriptions                            = []
  resource_providers                              = []
  root_parent_management_group_id                 = "parent-root"
  intermediate_root_management_group_id           = "existing-root"
  intermediate_root_management_group_display_name = "Existing root"
  move_subscriptions_to_target_management_group   = false
  custom_role_definitions = {
    test = {
      name        = "test-role"
      description = "Test role"
      permissions = { actions = ["*/read"], not_actions = [] }
    }
  }
  role_assignments = {
    test = {
      built_in_role_definition_name      = "Reader"
      user_assigned_managed_identity_key = "plan"
      scope                              = "management_group"
    }
  }
}

run "greenfield_does_not_lookup_new_root" {
  command = plan

  variables {
    intermediate_root_management_group_creation_enabled = true
  }

  assert {
    condition     = length(data.azurerm_management_group.alz) == 0 && length(azapi_resource.intermediate_root_management_group_managed) == 1
    error_message = "Greenfield must create the intermediate root without looking it up first."
  }
}

run "existing_root_uses_requested_scope" {
  command = plan

  variables {
    intermediate_root_management_group_creation_enabled = false
    existing_management_group_id                        = "existing-root"
    move_subscriptions_to_target_management_group       = true
    target_subscriptions                                = ["00000000-0000-0000-0000-000000000002"]
  }

  assert {
    condition     = length(azapi_resource.intermediate_root_management_group_managed) == 0 && data.azurerm_management_group.alz[0].name == "existing-root"
    error_message = "An existing intermediate root must be looked up and not created."
  }

  assert {
    condition     = azurerm_role_definition.alz["test"].scope == "/providers/Microsoft.Management/managementGroups/existing-root" && azurerm_role_assignment.alz["test"].scope == "/providers/Microsoft.Management/managementGroups/existing-root"
    error_message = "Role definitions and assignments must use the existing intermediate root scope."
  }

  assert {
    condition     = azapi_resource.subscription_placement["00000000-0000-0000-0000-000000000002"].parent_id == "/providers/Microsoft.Management/managementGroups/existing-root"
    error_message = "Subscription placement must use the existing intermediate root scope."
  }
}

run "classic_defaults_to_parent_scope" {
  command = plan

  variables {
    intermediate_root_management_group_creation_enabled = false
  }

  override_data {
    target = data.azurerm_management_group.alz[0]
    values = { id = "/providers/Microsoft.Management/managementGroups/parent-root" }
  }

  assert {
    condition     = data.azurerm_management_group.alz[0].name == "parent-root" && azurerm_role_assignment.alz["test"].scope == "/providers/Microsoft.Management/managementGroups/parent-root" && azurerm_role_definition.alz["test"].scope == "/providers/Microsoft.Management/managementGroups/parent-root"
    error_message = "The default existing-group lookup must preserve Bicep Classic's parent scope."
  }
}

run "tenant_root_is_existing_scope" {
  command = plan

  variables {
    intermediate_root_management_group_creation_enabled = false
    existing_management_group_id                        = "00000000-0000-0000-0000-000000000003"
  }

  override_data {
    target = data.azurerm_management_group.alz[0]
    values = { id = "/providers/Microsoft.Management/managementGroups/00000000-0000-0000-0000-000000000003" }
  }

  assert {
    condition     = length(azapi_resource.intermediate_root_management_group_managed) == 0 && azurerm_role_assignment.alz["test"].scope == "/providers/Microsoft.Management/managementGroups/00000000-0000-0000-0000-000000000003"
    error_message = "The tenant root must be looked up and used for role assignments, not created."
  }
}

