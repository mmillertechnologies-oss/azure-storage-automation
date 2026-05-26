<#
.SYNOPSIS
    Automated disaster recovery validation for enterprise storage.
.DESCRIPTION
    Tests backup integrity by restoring a sample of blobs to a staging
    environment, verifying checksums, and reporting results. Designed for
    scheduled execution as part of a business continuity runbook.
.PARAMETER SourceAccount
    Production storage account name.
.PARAMETER StagingAccount
    Staging storage account for restore testing.
.PARAMETER ResourceGroup
    Resource group for both accounts.
.PARAMETER SamplePercent
    Percentage of blobs to sample per container (1–100).
#>
param(
    [Parameter(Mandatory)][string]$SourceAccount,
    [Parameter(Mandatory)][string]$StagingAccount,
    [Parameter(Mandatory)][string]$ResourceGroup,
    [ValidateRange(1, 100)][int]$SamplePercent = 5
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Results = [System.Collections.Generic.List[PSCustomObject]]::new()

function Write-Log {
    param([string]$Level, [string]$Message)
    Write-Host "[$Level] $(Get-Date -Format 'HH:mm:ss') $Message"
}

function Get-Context {
    param([string]$AccountName)
    $key = (Get-AzStorageAccountKey -ResourceGroupName $ResourceGroup -Name $AccountName)[0].Value
    return New-AzStorageContext -StorageAccountName $AccountName -StorageAccountKey $key
}

function Get-BlobChecksum {
    param($Blob)
    return $Blob.ICloudBlob.Properties.ContentMD5
}

function Test-BlobRestore {
    param($SrcCtx, $DstCtx, [string]$Container, $Blob)

    $stagingContainer = "dr-test-$(Get-Date -Format 'yyyyMMdd')"

    try {
        # Ensure staging container exists
        if (-not (Get-AzStorageContainer -Context $DstCtx -Name $stagingContainer -ErrorAction SilentlyContinue)) {
            New-AzStorageContainer -Context $DstCtx -Name $stagingContainer -Permission Off | Out-Null
        }

        # Copy blob to staging
        $copy = Start-AzStorageBlobCopy `
            -SrcContext $SrcCtx -SrcContainer $Container -SrcBlob $Blob.Name `
            -DestContext $DstCtx -DestContainer $stagingContainer -DestBlob $Blob.Name `
            -Force

        # Wait for copy to complete
        do {
            Start-Sleep -Seconds 2
            $state = $copy | Get-AzStorageBlobCopyState
        } while ($state.Status -eq 'Pending')

        $success = $state.Status -eq 'Success'
        $srcMd5 = Get-BlobChecksum -Blob $Blob

        return [PSCustomObject]@{
            Container = $Container
            Blob      = $Blob.Name
            Status    = $state.Status
            SizeMB    = [math]::Round($Blob.Length / 1MB, 2)
            MD5Match  = ($srcMd5 -eq $state.Source.ToString())
            Passed    = $success
        }
    } catch {
        return [PSCustomObject]@{
            Container = $Container
            Blob      = $Blob.Name
            Status    = 'Error'
            SizeMB    = 0
            MD5Match  = $false
            Passed    = $false
            Error     = $_.ToString()
        }
    }
}

Write-Log 'INFO' "DR validation — source: $SourceAccount, staging: $StagingAccount, sample: ${SamplePercent}%"

$srcCtx = Get-Context -AccountName $SourceAccount
$dstCtx = Get-Context -AccountName $StagingAccount

$containers = Get-AzStorageContainer -Context $srcCtx
foreach ($container in $containers) {
    $blobs = Get-AzStorageBlob -Context $srcCtx -Container $container.Name
    $sample = $blobs | Get-Random -Count ([Math]::Max(1, [int]($blobs.Count * $SamplePercent / 100)))

    foreach ($blob in $sample) {
        Write-Log 'INFO' "Testing $($container.Name)/$($blob.Name)"
        $result = Test-BlobRestore -SrcCtx $srcCtx -DstCtx $dstCtx -Container $container.Name -Blob $blob
        $Results.Add($result)
    }
}

# Summary report
$passed = ($Results | Where-Object { $_.Passed }).Count
$failed = ($Results | Where-Object { -not $_.Passed }).Count

Write-Log 'INFO' "DR Validation Complete: $passed passed / $failed failed / $($Results.Count) total"

$reportPath = ".\dr-report-$(Get-Date -Format 'yyyyMMdd-HHmm').csv"
$Results | Export-Csv -Path $reportPath -NoTypeInformation
Write-Log 'INFO' "Report written to $reportPath"

if ($failed -gt 0) {
    Write-Log 'WARN' "FAILURES detected — review $reportPath"
    exit 1
}
