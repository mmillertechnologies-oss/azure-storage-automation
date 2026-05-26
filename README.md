# Azure Storage Automation Suite

PowerShell runbooks, Python tooling, and Terraform IaC for enterprise storage operations. Built from patterns used managing 6PB of storage infrastructure across five arrays at Microsoft.

Covers the operational toil that matters in production: automated tiering, DR validation, capacity forecasting, and Azure NetApp Files provisioning.

## Contents

```
powershell/
├── storage-tiering.ps1     — Move blobs between Hot/Cool/Archive based on access age
└── dr-validation.ps1       — Restore sample blobs to staging, verify checksums, report

python/
├── capacity_report.py      — Pull Azure Monitor metrics, forecast days to threshold, export CSV
└── requirements.txt

terraform/
├── main.tf                 — Azure NetApp Files account, pool, volumes, Monitor alerts
├── variables.tf
└── outputs.tf
```

## Storage Tiering

Evaluates last-modified timestamps across all containers in a storage account and moves blobs to Cool or Archive tier based on configurable thresholds.

```powershell
# Preview what would move (no changes made)
.\powershell\storage-tiering.ps1 `
  -StorageAccount "prodstorageacct" `
  -ResourceGroup "storage-rg" `
  -ColdTierAgeDays 30 `
  -DryRun

# Execute tiering
.\powershell\storage-tiering.ps1 `
  -StorageAccount "prodstorageacct" `
  -ResourceGroup "storage-rg" `
  -ColdTierAgeDays 30
```

Logs every action to a dated `.log` file. Runs cleanly as an Azure Automation runbook on a schedule.

## DR Validation

Samples a configurable percentage of blobs per container, restores them to a staging account, and compares MD5 checksums. Exports a CSV report and exits non-zero if any restore fails — designed to fail CI/alerting pipelines intentionally.

```powershell
.\powershell\dr-validation.ps1 `
  -SourceAccount "prodstorageacct" `
  -StagingAccount "drstagingtestacct" `
  -ResourceGroup "storage-rg" `
  -SamplePercent 5
```

Output:
```
[INFO] DR Validation Complete: 47 passed / 0 failed / 47 total
[INFO] Report written to .\dr-report-20250115-0230.csv
```

## Capacity Forecasting

Pulls 30 days of `UsedCapacity` metrics from Azure Monitor, fits a linear trend per account, and forecasts how many days until the configured threshold (default 80%) is hit.

```bash
pip install -r python/requirements.txt

export AZURE_SUBSCRIPTION_ID="your-sub-id"
export AZURE_RESOURCE_GROUP="storage-rg"   # optional — omit to scan all
export WARN_THRESHOLD_PCT=80
export LOOKBACK_DAYS=30

python python/capacity_report.py
```

Output:
```
Account                          Used       Util%   Days  Warnings
--------------------------------------------------------------------------------
prodstorageacct01            8432.1 GB    67.5%    142
prodstorageacct02            3981.4 GB    79.8%     11  utilization 79.8% >= 80%, only 11d to threshold ⚠
archivestorage01              412.0 GB     8.2%    N/A
```

Full CSV written to `capacity-report-YYYYMMDD-HHMM.csv`.

## Azure NetApp Files — Terraform

Provisions a NetApp account, capacity pool, and per-workload volumes with NFS/SMB export policies and an Azure Monitor alert at 80% pool utilization.

```bash
cd terraform
terraform init
terraform plan -var-file="prod.tfvars"
terraform apply -var-file="prod.tfvars"
```

Example `prod.tfvars`:
```hcl
resource_group_name   = "storage-rg"
prefix                = "prod"
service_level         = "Premium"
pool_size_tb          = 16
delegated_subnet_id   = "/subscriptions/.../subnets/netapp-subnet"
alert_action_group_id = "/subscriptions/.../actionGroups/oncall"

volumes = {
  sql-data = {
    size_gb      = 2048
    mount_path   = "/sql-data"
    protocols    = ["NFSv4.1"]
    allowed_cidr = ["10.0.1.0/24"]
  }
  file-share = {
    size_gb      = 4096
    mount_path   = "/file-share"
    protocols    = ["CIFS"]
    allowed_cidr = ["10.0.0.0/16"]
  }
}

tags = {
  environment = "production"
  team        = "storage-ops"
}
```

## Requirements

**PowerShell scripts:** Az PowerShell module (`Install-Module Az`)  
**Python:** Python 3.11+, azure-identity, azure-mgmt-monitor, azure-mgmt-storage  
**Terraform:** Terraform 1.5+, Azure credentials via `az login` or service principal
