#!/usr/bin/env bash
set -euo pipefail

PROJECT="nixner"
EMAIL="marius.niveri@gmail.com"
CHANNEL_NAME_DISPLAY="Marius Email"
BACKUP_BUCKET="gs://nixner-hc-backups"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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
  local path="$3"

  local existing
  existing=$(gcloud monitoring uptime list-configs \
    --project="$PROJECT" \
    --filter="displayName=\"$display_name\"" \
    --format="value(name)" | head -n 1)

  if [ -n "$existing" ]; then
    echo "Uptime check exists: $display_name ($existing)"
    return
  fi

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

echo "==> Ensuring external HTTPS uptime check (hc.niveri.dev)"
ensure_uptime_check "brainix: hc.niveri.dev" "hc.niveri.dev" "/api/v1/auth/status"

echo "==> Ensuring brainix alert policies"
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

echo "==> Reconciling 30-day GCS backup retention lifecycle rule ($BACKUP_BUCKET)"
if gcloud storage buckets describe "$BACKUP_BUCKET" --project="$PROJECT" >/dev/null 2>&1; then
  gcloud storage buckets update "$BACKUP_BUCKET" \
    --project="$PROJECT" \
    --lifecycle-file="$SCRIPT_DIR/lifecycle-hc-backups.json" >/dev/null
  echo "Applied 30-day retention rule to $BACKUP_BUCKET"
else
  echo "WARN: Bucket $BACKUP_BUCKET not found; skip lifecycle update until created." >&2
fi

echo "==> Done! All brainix GCP alerting and backup retention resources are reconciled."
