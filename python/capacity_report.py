#!/usr/bin/env python3
"""
Storage capacity report and trend forecasting.

Pulls metrics from Azure Monitor, computes growth rates per storage account,
and forecasts days until capacity threshold is hit. Outputs CSV and prints
a summary table.
"""

import csv
import os
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone

from azure.identity import DefaultAzureCredential
from azure.mgmt.monitor import MonitorManagementClient
from azure.mgmt.storage import StorageManagementClient


SUBSCRIPTION_ID = os.environ["AZURE_SUBSCRIPTION_ID"]
RESOURCE_GROUP = os.environ.get("AZURE_RESOURCE_GROUP", "")
WARN_THRESHOLD_PCT = float(os.environ.get("WARN_THRESHOLD_PCT", "80"))
LOOKBACK_DAYS = int(os.environ.get("LOOKBACK_DAYS", "30"))


@dataclass
class AccountMetrics:
    name: str
    capacity_bytes: float = 0.0
    capacity_limit_bytes: float = 0.0
    avg_daily_growth_bytes: float = 0.0
    days_to_threshold: float | None = None
    utilization_pct: float = 0.0
    warnings: list[str] = field(default_factory=list)


def get_capacity_metrics(
    monitor_client: MonitorManagementClient,
    resource_id: str,
    lookback_days: int,
) -> list[float]:
    """Return daily UsedCapacity values (bytes) for the past N days."""
    end = datetime.now(tz=timezone.utc)
    start = end - timedelta(days=lookback_days)

    metrics = monitor_client.metrics.list(
        resource_uri=resource_id,
        timespan=f"{start.isoformat()}/{end.isoformat()}",
        interval="P1D",
        metricnames="UsedCapacity",
        aggregation="Average",
    )

    values = []
    for item in metrics.value:
        for ts in item.timeseries:
            for dp in ts.data:
                if dp.average is not None:
                    values.append(dp.average)
    return values


def forecast_days_to_threshold(
    values: list[float], limit_bytes: float, threshold_pct: float
) -> float | None:
    """Linear regression forecast. Returns None if trend is flat or declining."""
    if len(values) < 2:
        return None
    n = len(values)
    xs = list(range(n))
    x_mean = sum(xs) / n
    y_mean = sum(values) / n
    num = sum((x - x_mean) * (y - y_mean) for x, y in zip(xs, values))
    den = sum((x - x_mean) ** 2 for x in xs)
    if den == 0 or num <= 0:
        return None
    slope = num / den  # bytes per day
    target = limit_bytes * threshold_pct / 100
    remaining = target - values[-1]
    if remaining <= 0:
        return 0.0
    return remaining / slope


def build_report(resource_group: str = "") -> list[AccountMetrics]:
    cred = DefaultAzureCredential()
    storage_client = StorageManagementClient(cred, SUBSCRIPTION_ID)
    monitor_client = MonitorManagementClient(cred, SUBSCRIPTION_ID)

    accounts = (
        storage_client.storage_accounts.list_by_resource_group(resource_group)
        if resource_group
        else storage_client.storage_accounts.list()
    )

    report: list[AccountMetrics] = []
    for account in accounts:
        metrics = AccountMetrics(name=account.name)
        capacity_values = get_capacity_metrics(
            monitor_client, account.id, LOOKBACK_DAYS
        )

        if not capacity_values:
            metrics.warnings.append("no capacity data")
            report.append(metrics)
            continue

        metrics.capacity_bytes = capacity_values[-1]
        # Sku-based limit lookup is approximate; adjust per your environment.
        sku_limits = {"Standard_LRS": 5e12, "Premium_LRS": 4e12}
        metrics.capacity_limit_bytes = sku_limits.get(
            account.sku.name if account.sku else "", 5e12
        )
        metrics.utilization_pct = (
            metrics.capacity_bytes / metrics.capacity_limit_bytes * 100
        )

        if len(capacity_values) >= 2:
            metrics.avg_daily_growth_bytes = (
                capacity_values[-1] - capacity_values[0]
            ) / len(capacity_values)

        metrics.days_to_threshold = forecast_days_to_threshold(
            capacity_values, metrics.capacity_limit_bytes, WARN_THRESHOLD_PCT
        )

        if metrics.utilization_pct >= WARN_THRESHOLD_PCT:
            metrics.warnings.append(f"utilization {metrics.utilization_pct:.1f}% >= {WARN_THRESHOLD_PCT}%")
        if metrics.days_to_threshold is not None and metrics.days_to_threshold < 30:
            metrics.warnings.append(f"only {metrics.days_to_threshold:.0f}d to {WARN_THRESHOLD_PCT}% threshold")

        report.append(metrics)

    return report


def write_csv(report: list[AccountMetrics], path: str) -> None:
    with open(path, "w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(
            ["Account", "Used (GB)", "Limit (GB)", "Utilization %",
             "Daily Growth (GB)", "Days to Threshold", "Warnings"]
        )
        for m in report:
            writer.writerow([
                m.name,
                round(m.capacity_bytes / 1e9, 1),
                round(m.capacity_limit_bytes / 1e9, 1),
                round(m.utilization_pct, 1),
                round(m.avg_daily_growth_bytes / 1e9, 3),
                round(m.days_to_threshold, 0) if m.days_to_threshold is not None else "N/A",
                "; ".join(m.warnings) if m.warnings else "",
            ])


def print_summary(report: list[AccountMetrics]) -> None:
    print(f"\n{'Account':<30} {'Used':>10} {'Util%':>7} {'Days':>6}  Warnings")
    print("-" * 80)
    for m in report:
        used = f"{m.capacity_bytes / 1e9:.1f} GB"
        util = f"{m.utilization_pct:.1f}%"
        days = f"{m.days_to_threshold:.0f}" if m.days_to_threshold is not None else "N/A"
        warn = ", ".join(m.warnings) if m.warnings else ""
        flag = " ⚠" if m.warnings else ""
        print(f"{m.name:<30} {used:>10} {util:>7} {days:>6}  {warn}{flag}")
    print()


if __name__ == "__main__":
    report = build_report(RESOURCE_GROUP)
    ts = datetime.now().strftime("%Y%m%d-%H%M")
    csv_path = f"capacity-report-{ts}.csv"
    write_csv(report, csv_path)
    print_summary(report)
    print(f"Full report: {csv_path}")
