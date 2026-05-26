<#
.SYNOPSIS
    Automated storage tiering for enterprise arrays.
.DESCRIPTION
    Evaluates access patterns across storage pools and moves data between
    performance tiers based on configurable thresholds. Logs all operations
    to Azure Monitor and generates a summary report.
.PARAMETER StorageAccount
    Azure Storage account name.
.PARAMETER ResourceGroup
    Resource group containing the storage account.
.PARAMETER ColdTierAgeDays
    Files not accessed within this many days move to cool/archive tier.
.PARAMETER DryRun
    Log actions without executing them.
#>
param(
    [Parameter(Mandatory)][string]$StorageAccount,
    [Parameter(Mandatory)][string]$ResourceGroup,
    [int]$ColdTierAgeDays = 30,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Script:Moved = 0
$Script:Skipped = 0
$Script:Errors = 0

function Write-Log {
    param([string]$Level, [string]$Message)
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] [$Level] $Message"
    Write-Host $line
    Add-Content -Path ".\tiering-$(Get-Date -Format 'yyyyMMdd').log" -Value $line
}

function Get-StorageContext {
    try {
        $key = (Get-AzStorageAccountKey -ResourceGroupName $ResourceGroup -Name $StorageAccount)[0].Value
        return New-AzStorageContext -StorageAccountName $StorageAccount -StorageAccountKey $key
    } catch {
        Write-Log 'ERROR' "Failed to get storage context: $_"
        throw
    }
}

function Set-BlobTier {
    param(
        [Microsoft.Azure.Commands.Common.Authentication.Abstractions.IStorageContext]$Context,
        [string]$Container,
        [string]$BlobName,
        [string]$Tier
    )
    if ($DryRun) {
        Write-Log 'DRY-RUN' "Would move $Container/$BlobName to $Tier"
        return
    }
    try {
        Set-AzStorageBlobTier -Context $Context -Container $Container -Blob $BlobName -Tier $Tier
        Write-Log 'INFO' "Moved $Container/$BlobName to $Tier tier"
        $Script:Moved++
    } catch {
        Write-Log 'ERROR' "Failed to tier $Container/$BlobName : $_"
        $Script:Errors++
    }
}

function Invoke-TieringPass {
    param($Context)
    $cutoff = (Get-Date).AddDays(-$ColdTierAgeDays)

    $containers = Get-AzStorageContainer -Context $Context
    foreach ($container in $containers) {
        $blobs = Get-AzStorageBlob -Context $Context -Container $container.Name
        foreach ($blob in $blobs) {
            $lastAccess = $blob.ICloudBlob.Properties.LastModified.DateTime

            if ($lastAccess -lt $cutoff -and $blob.ICloudBlob.Properties.StandardBlobTier -ne 'Cool') {
                Set-BlobTier -Context $Context -Container $container.Name -BlobName $blob.Name -Tier 'Cool'
            } elseif ($lastAccess -lt $cutoff.AddDays(-60) -and $blob.ICloudBlob.Properties.StandardBlobTier -ne 'Archive') {
                Set-BlobTier -Context $Context -Container $container.Name -BlobName $blob.Name -Tier 'Archive'
            } else {
                $Script:Skipped++
            }
        }
    }
}

Write-Log 'INFO' "Starting tiering pass — account: $StorageAccount, cold threshold: ${ColdTierAgeDays}d, dry-run: $DryRun"

$ctx = Get-StorageContext
Invoke-TieringPass -Context $ctx

Write-Log 'INFO' "Complete — moved: $($Script:Moved), skipped: $($Script:Skipped), errors: $($Script:Errors)"
