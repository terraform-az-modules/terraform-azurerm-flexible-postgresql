# Unit tests with mocked providers: no Azure credentials needed.
# Run: terraform test -test-directory=tests/unit

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000001"
      object_id       = "00000000-0000-0000-0000-000000000002"
      subscription_id = "00000000-0000-0000-0000-000000000003"
    }
  }

  mock_resource "azurerm_postgresql_flexible_server" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.DBforPostgreSQL/flexibleServers/pgsql-fs-test"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/pgsql-mid-test"
      principal_id = "00000000-0000-0000-0000-000000000004"
    }
  }

  mock_resource "azurerm_key_vault_key" {
    defaults = {
      id = "https://kv-test.vault.azure.net/keys/cmk-key-test/00000000000000000000000000000001"
    }
  }
}

mock_provider "azuread" {
  mock_data "azuread_group" {
    defaults = {
      object_id = "00000000-0000-0000-0000-000000000005"
    }
  }
}

mock_provider "random" {}

variables {
  name                          = "test"
  environment                   = "dev"
  label_order                   = ["name", "environment"]
  resource_group_name           = "rg-test"
  location                      = "centralindia"
  admin_username                = "pgadmin"
  admin_password                = "Test-Passw0rd-only"
  log_analytics_workspace_id    = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
  active_directory_auth_enabled = false
  cmk_encryption_enabled        = false
}

run "public_server_with_firewall_rules" {
  command = apply

  variables {
    public_network_access_enabled = true
    database_names                = ["maindb", "appdb"]
    firewall_rules = [
      {
        name             = "allow-office"
        start_ip_address = "203.0.113.10"
        end_ip_address   = "203.0.113.10"
      }
    ]
    server_configuration = {
      "log_connections" = "on"
    }
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.main[0].public_network_access_enabled == true
    error_message = "Server should allow public network access."
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_firewall_rule.main) == 1
    error_message = "One firewall rule should be created."
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_database.main) == 2
    error_message = "Two databases should be created."
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_configuration.main) == 1
    error_message = "One server configuration should be set."
  }

  assert {
    condition     = length(azurerm_monitor_diagnostic_setting.postgresql) == 1
    error_message = "Diagnostic setting should be created by default."
  }

  assert {
    condition     = length(azurerm_private_endpoint.pep) == 0
    error_message = "No private endpoint by default."
  }

  assert {
    condition     = output.postgresql_flexible_server_id == azurerm_postgresql_flexible_server.main[0].id
    error_message = "Output postgresql_flexible_server_id should match the server ID."
  }
}

run "private_by_default_skips_firewall_rules" {
  command = plan

  variables {
    firewall_rules = [
      {
        name             = "ignored"
        start_ip_address = "203.0.113.10"
        end_ip_address   = "203.0.113.10"
      }
    ]
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.main[0].public_network_access_enabled == false
    error_message = "Public network access should be off by default."
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_firewall_rule.main) == 0
    error_message = "Firewall rules should only apply to public servers."
  }
}

run "vnet_integration" {
  command = plan

  variables {
    delegated_subnet_id          = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/subnet1"
    vnet_int_private_dns_zone_id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.postgres.database.azure.com"
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.main[0].private_dns_zone_id == var.vnet_int_private_dns_zone_id
    error_message = "Server should use vnet_int_private_dns_zone_id."
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.main[0].delegated_subnet_id == var.delegated_subnet_id
    error_message = "Server should use the delegated subnet."
  }
}

run "private_endpoint" {
  command = apply

  variables {
    enable_private_endpoint    = true
    private_endpoint_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.Network/virtualNetworks/vnet-test/subnets/subnet2"
    private_dns_zone_id        = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.Network/privateDnsZones/privatelink.postgres.database.azure.com"
  }

  assert {
    condition     = length(azurerm_private_endpoint.pep) == 1
    error_message = "One private endpoint should be created."
  }

  assert {
    condition     = azurerm_private_endpoint.pep[0].private_dns_zone_group[0].private_dns_zone_ids == tolist([var.private_dns_zone_id])
    error_message = "Private endpoint should use private_dns_zone_id."
  }
}

run "customer_managed_key" {
  command = apply

  variables {
    cmk_encryption_enabled = true
    key_vault_id           = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/rg-test/providers/Microsoft.KeyVault/vaults/kv-test"
    admin_objects_ids      = ["00000000-0000-0000-0000-000000000002"]
  }

  assert {
    condition     = length(azurerm_key_vault_key.cmk_key) == 1 && length(azurerm_user_assigned_identity.identity) == 1
    error_message = "CMK key and user assigned identity should be created."
  }

  assert {
    condition     = azurerm_postgresql_flexible_server.main[0].identity[0].type == "SystemAssigned, UserAssigned"
    error_message = "Server should have system and user assigned identities with CMK."
  }

  assert {
    condition     = length(azurerm_role_assignment.identity_assigned) == 1 && length(azurerm_role_assignment.rbac_keyvault_crypto_officer) == 1
    error_message = "Key Vault role assignments should be created."
  }
}

run "entra_admin" {
  command = plan

  variables {
    active_directory_auth_enabled = true
    principal_name                = "pg-admins"
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server_active_directory_administrator.main) == 1
    error_message = "Entra admin should be created when principal_name is set."
  }
}

run "disabled" {
  command = plan

  variables {
    enabled = false
  }

  assert {
    condition     = length(azurerm_postgresql_flexible_server.main) == 0
    error_message = "Nothing should be created when enabled = false."
  }

  assert {
    condition     = output.postgresql_flexible_server_id == null
    error_message = "Output should be null when disabled."
  }
}
