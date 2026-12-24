#!/usr/bin/env bash
set -euo pipefail

PROJECT="nixner"
PROJECT_NUMBER="113070511356"
BILLING_ACCOUNT="014099-23CAF8-54D91D"
EMAIL="marius.niveri@gmail.com"
CHANNEL_NAME_DISPLAY="Marius Email"
BUDGET_DISPLAY="nixner Monthly Budget (100 EUR)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> Ensuring required APIs are enabled"
gcloud services enable \
  monitoring.googleapis.com \
  logging.googleapis.com \
  billingbudgets.googleapis.com \
  --project="$PROJECT" >/dev/null

echo "==> Ensuring email notification channel ($EMAIL)"
CHANNEL_ID=$(gcloud beta monitoring channels list \
  --project="$PROJECT" \
  --filter="type=\"email\" AND labels.email_address=\"$EMAIL\"" \
  --format="value(name)" | head -n 1)

if [ -z "$CHANNEL_ID" ]; then
  CHANNEL_ID=$(gcloud beta monitoring channels create \
    --project="$PROJECT" \
    --type=email \
    --display-name="$CHANNEL_NAME_DISPLAY" \
    --channel-labels="email_address=$EMAIL" \
    --format="value(name)")
  echo "Created channel: $CHANNEL_ID"
else
  echo "Reusing channel: $CHANNEL_ID"
fi

ensure_uptime_check() {
  local display_name="$1"
  local host="$2"
  local path="${3:-/}"

  local existing
  existing=$(gcloud monitoring uptime list-configs \
    --project="$PROJECT" \
    --filter="displayName=\"$display_name\"" \
    --format="value(name)" | head -n 1)

  if [ -n "$existing" ]; then
    echo "Uptime check exists: $display_name ($existing)"
    return
  fi

  # GCP Uptime Checks automatically follow HTTP redirects, so redirect domains
  # (e.g. niveri.de -> marius.niveri.dev) also verify TLS + redirect + final 2xx.
  gcloud monitoring uptime create "$display_name" \
    --project="$PROJECT" \
    --resource-type=uptime-url \
    --resource-labels="host=$host,project_id=$PROJECT" \
    --protocol=https \
    --port=443 \
    --path="$path" \
    --validate-ssl=true \
    --status-classes=2xx \
    --period=1 \
    --timeout=10 \
    --regions=europe,usa-virginia,usa-oregon \
    --format="value(name)"
  echo "Created uptime check: $display_name"
}

echo "==> Ensuring external HTTPS uptime checks"
ensure_uptime_check "nixner: marius.niveri.dev" "marius.niveri.dev"
ensure_uptime_check "nixner: josis.art" "josis.art"
ensure_uptime_check "nixner: terratracker.niveri.dev" "terratracker.niveri.dev"
ensure_uptime_check "nixner: niveri.de" "niveri.de"
ensure_uptime_check "nixner: nix-cache.niveri.dev" "nix-cache.niveri.dev" "/health"

echo "==> Ensuring alert policies"
for policy_file in "$SCRIPT_DIR"/policy-*.json; do
  display_name=$(jq -r .displayName "$policy_file")
  existing=$(gcloud monitoring policies list \
    --project="$PROJECT" \
    --filter="displayName=\"$display_name\"" \
    --format="value(name)" | head -n 1)

  tmp_policy=$(mktemp)
  jq --arg ch "$CHANNEL_ID" '.notificationChannels = [$ch]' "$policy_file" > "$tmp_policy"

  if [ -n "$existing" ]; then
    gcloud monitoring policies update "$existing" \
      --project="$PROJECT" \
      --policy-from-file="$tmp_policy" \
      --format="value(name)" >/dev/null
    echo "Updated policy: $display_name"
  else
    gcloud monitoring policies create \
      --project="$PROJECT" \
      --policy-from-file="$tmp_policy" \
      --format="value(name)" >/dev/null
    echo "Created policy: $display_name"
  fi
  rm -f "$tmp_policy"
done

echo "==> Ensuring monthly billing budget (100 EUR)"
existing_budget=$(gcloud billing budgets list \
  --billing-account="$BILLING_ACCOUNT" \
  --filter="displayName=\"$BUDGET_DISPLAY\"" \
  --format="value(name)" | head -n 1)

if [ -n "$existing_budget" ]; then
  echo "Budget exists: $BUDGET_DISPLAY ($existing_budget)"
else
  gcloud billing budgets create \
    --billing-account="$BILLING_ACCOUNT" \
    --display-name="$BUDGET_DISPLAY" \
    --budget-amount=100EUR \
    --calendar-period=month \
    --filter-projects="projects/$PROJECT_NUMBER" \
    --threshold-rule=percent=0.50 \
    --threshold-rule=percent=0.80 \
    --threshold-rule=percent=1.00 \
    --threshold-rule=percent=1.00,basis=forecasted-spend \
    --notifications-rule-monitoring-notification-channels="$CHANNEL_ID" \
    --format="value(name)" >/dev/null
  echo "Created budget: $BUDGET_DISPLAY"
fi

echo "==> Done! All GCP alerting resources are reconciled."
