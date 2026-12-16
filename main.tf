##-----------------------------------------------------------------------------
## Tagging Module – Applies standard tags to all resources
##-----------------------------------------------------------------------------
module "labels" {
  source          = "terraform-az-modules/tags/azurerm"
  version         = "1.0.2"
  name            = var.custom_name == null ? var.name : var.custom_name
  location        = var.location
  environment     = var.environment
  managedby       = var.managedby
  label_order     = var.label_order
  repository      = var.repository
  deployment_mode = var.deployment_mode
  extra_tags      = var.extra_tags
}

##-----------------------------------------------------------------------------
## Random Password Resource.
## Will be passed as admin password of mysql server when admin password is not passed manually as variable.
##-----------------------------------------------------------------------------
resource "random_password" "main" {
  count       = var.generate_random_password && var.admin_password == null ? 1 : 0
  length      = var.admin_password_length
  min_upper   = var.min_upper
  min_lower   = var.min_lower
  min_numeric = var.min_numeric
  special     = var.special
}

##-----------------------------------------------------------------------------
## Below resource will create postgresql flexible server.
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server" "main" {
  count                             = var.enabled ? 1 : 0
  name                              = var.resource_position_prefix ? format("pgsql-fs-%s", local.name) : format("%s-pgsql-fs", local.name)
  resource_group_name               = var.resource_group_name
  location                          = var.location
  administrator_login               = var.admin_username
  administrator_password            = var.admin_password != null ? var.admin_password : (var.generate_random_password ? random_password.main[0].result : null)
  backup_retention_days             = var.backup_retention_days
  delegated_subnet_id               = var.delegated_subnet_id
  private_dns_zone_id               = var.vnet_int_private_dns_zone_id
  public_network_access_enabled     = var.public_network_access_enabled
  sku_name                          = var.sku_name
  create_mode                       = var.create_mode
  geo_redundant_backup_enabled      = var.geo_redundant_backup_enabled
  point_in_time_restore_time_in_utc = var.create_mode == "PointInTimeRestore" ? var.point_in_time_restore_time_in_utc : null
  source_server_id                  = var.create_mode == "PointInTimeRestore" ? var.source_server_id : null
  storage_mb                        = var.storage_mb
  auto_grow_enabled                 = var.auto_grow_enabled
  version                           = var.postgresql_version
  zone                              = var.zone
  tags                              = module.labels.tags
  dynamic "high_availability" {
    for_each = toset(var.high_availability != null ? [var.high_availability] : [])

    content {
      mode                      = high_availability.value.mode
      standby_availability_zone = lookup(high_availability.value, "standby_availability_zone", 1)
    }
  }

  dynamic "authentication" {
    for_each = var.enabled && var.active_directory_auth_enabled ? [1] : [0]

    content {
      active_directory_auth_enabled = var.active_directory_auth_enabled
      tenant_id                     = data.azurerm_client_config.current.tenant_id
      password_auth_enabled         = var.password_auth_enabled
    }
  }
  dynamic "maintenance_window" {
    for_each = var.maintenance_window_enabled ? [1] : []

    content {
      day_of_week  = var.maintenance_window_day_of_week
      start_hour   = var.maintenance_window_start_hour
      start_minute = var.maintenance_window_start_minute
    }

  }

  identity {
    type         = var.cmk_encryption_enabled ? "SystemAssigned, UserAssigned" : "SystemAssigned"
    identity_ids = var.cmk_encryption_enabled ? [azurerm_user_assigned_identity.identity[0].id] : null
  }

  dynamic "customer_managed_key" {
    for_each = var.cmk_encryption_enabled ? [1] : []
    content {
      key_vault_key_id                     = azurerm_key_vault_key.cmk_key[0].id
      primary_user_assigned_identity_id    = azurerm_user_assigned_identity.identity[0].id
      geo_backup_key_vault_key_id          = var.geo_redundant_backup_enabled ? var.geo_backup_key_vault_key_id : null
      geo_backup_user_assigned_identity_id = var.geo_redundant_backup_enabled ? var.geo_backup_user_assigned_identity_id : null
    }
  }

  lifecycle {
    ignore_changes = [administrator_password, authentication]
  }
}

##-----------------------------------------------------------------------------
## Key Vault Key - Deploy encryption key
##-----------------------------------------------------------------------------
resource "azurerm_key_vault_key" "cmk_key" {
  count           = var.enabled && var.cmk_encryption_enabled ? 1 : 0
  name            = var.resource_position_prefix ? format("cmk-key-pgsql-fs-%s", local.name) : format("%s-cmk-key-pgsql-fs", local.name)
  key_vault_id    = var.key_vault_id
  key_type        = var.key_type
  key_size        = var.key_size
  expiration_date = var.key_expiration_date
  key_opts        = var.key_permissions
  dynamic "rotation_policy" {
    for_each = var.rotation_policy_config.enabled ? [1] : []
    content {
      automatic {
        time_before_expiry = var.rotation_policy_config.time_before_expiry
      }
      expire_after         = var.rotation_policy_config.expire_after
      notify_before_expiry = var.rotation_policy_config.notify_before_expiry
    }
  }
}

##-----------------------------------------------------------------------------
## Below resource will create postgresql flexible database.
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server_database" "main" {
  count      = var.enabled ? length(var.database_names) : 0
  name       = var.database_names[count.index]
  server_id  = join("", azurerm_postgresql_flexible_server.main[*].id)
  charset    = var.charset
  collation  = var.collation
  depends_on = [azurerm_postgresql_flexible_server.main]
}

##-----------------------------------------------------------------------------
## PostgreSQL Server Configuration
## Manages all server parameters including azure.extensions
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server_configuration" "main" {
  for_each  = var.enabled ? var.server_configuration : {}
  name      = each.key
  server_id = azurerm_postgresql_flexible_server.main[0].id
  value     = each.value

  depends_on = [azurerm_postgresql_flexible_server.main]
}


##------------------------------------------------------------------------
## Manages Diagnostic settings for a PostgreSQL Server.
##------------------------------------------------------------------------
resource "azurerm_monitor_diagnostic_setting" "postgresql" {
  count                          = var.enabled && var.enable_diagnostic ? 1 : 0
  name                           = var.resource_position_prefix ? format("pgsql-diag-log-%s", local.name) : format("%s-pgsql-diag-log", local.name)
  target_resource_id             = join("", azurerm_postgresql_flexible_server.main[*].id)
  log_analytics_workspace_id     = var.log_analytics_workspace_id
  storage_account_id             = var.storage_account_id
  eventhub_name                  = var.eventhub_name
  eventhub_authorization_rule_id = var.eventhub_authorization_rule_id
  log_analytics_destination_type = var.log_analytics_destination_type
  dynamic "enabled_log" {
    for_each = length(var.log_category) > 0 ? var.log_category : var.log_category_group
    content {
      category       = length(var.log_category) > 0 ? enabled_log.value : null
      category_group = length(var.log_category) > 0 ? null : enabled_log.value
    }
  }

  dynamic "enabled_metric" {
    for_each = var.metric_enabled ? ["AllMetrics"] : []
    content {
      category = enabled_metric.value
    }
  }
  lifecycle {
    ignore_changes = [log_analytics_destination_type]
  }
}

##-----------------------------------------------------------------------------
## Below resource will create PostgreSQL server Active Directory administrator.
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server_active_directory_administrator" "main" {
  count               = var.enabled && var.active_directory_auth_enabled && var.principal_name != null ? 1 : 0
  server_name         = azurerm_postgresql_flexible_server.main[0].name
  resource_group_name = var.resource_group_name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = data.azuread_group.main[0].object_id
  principal_name      = var.principal_name
  principal_type      = var.principal_type
  lifecycle {
    ignore_changes = [tenant_id, object_id]
  }
}

##-----------------------------------------------------------------------------
## Private Endpoint
##-----------------------------------------------------------------------------
resource "azurerm_private_endpoint" "pep" {
  count               = var.enabled && var.enable_private_endpoint ? 1 : 0
  name                = var.resource_position_prefix ? format("pe-%s", azurerm_postgresql_flexible_server.main[0].name) : format("%s-pe", azurerm_postgresql_flexible_server.main[0].name)
  location            = var.private_endpoint_location == null ? var.location : var.private_endpoint_location
  resource_group_name = var.resource_group_name
  subnet_id           = var.private_endpoint_subnet_id
  tags                = module.labels.tags

  private_service_connection {
    name                           = var.resource_position_prefix ? format("psc-%s", azurerm_postgresql_flexible_server.main[0].name) : format("%s-psc", azurerm_postgresql_flexible_server.main[0].name)
    is_manual_connection           = false
    private_connection_resource_id = azurerm_postgresql_flexible_server.main[0].id
    subresource_names              = ["postgresqlServer"]
  }

  private_dns_zone_group {
    name                 = var.resource_position_prefix ? format("dns-zone-group-%s", azurerm_postgresql_flexible_server.main[0].name) : format("%s-dns-zone-group", azurerm_postgresql_flexible_server.main[0].name)
    private_dns_zone_ids = [var.private_dns_zone_id]
  }

  lifecycle {
    ignore_changes = [
      tags,
    ]
  }
}

##-----------------------------------------------------------------------------
## PostgreSQL Flexible Server Firewall Rules
## Only applicable when public_network_access_enabled = true
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server_firewall_rule" "main" {
  for_each = var.enabled && var.public_network_access_enabled ? {
    for rule in var.firewall_rules : rule.name => rule
  } : {}

  name             = each.value.name
  server_id        = azurerm_postgresql_flexible_server.main[0].id
  start_ip_address = each.value.start_ip_address
  end_ip_address   = each.value.end_ip_address

  depends_on = [azurerm_postgresql_flexible_server.main]
}

##-----------------------------------------------------------------------------
## PostgreSQL Flexible Server Active Directory Additional Administrators
##-----------------------------------------------------------------------------
resource "azurerm_postgresql_flexible_server_active_directory_administrator" "additional" {
  for_each            = var.enabled && var.active_directory_auth_enabled ? var.additional_entra_admins : {}
  server_name         = azurerm_postgresql_flexible_server.main[0].name
  resource_group_name = var.resource_group_name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = each.value.object_id
  principal_name      = each.value.principal_name
  principal_type      = each.value.principal_type

  # Serialise with the group admin — concurrent admin writes on one server conflict.
  depends_on = [azurerm_postgresql_flexible_server_active_directory_administrator.main]
}