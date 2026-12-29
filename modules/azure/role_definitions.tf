resource "azurerm_role_definition" "alz" {
  for_each    = var.custom_role_definitions
  name        = each.value.name
  scope       = var.intermediate_root_management_group_creation_enabled ? azapi_resource.intermediate_root_management_group_managed[0].id : data.azurerm_management_group.alz[0].id
  description = each.value.description

  permissions {
    actions     = each.value.permissions.actions
    not_actions = each.value.permissions.not_actions
  }
}
