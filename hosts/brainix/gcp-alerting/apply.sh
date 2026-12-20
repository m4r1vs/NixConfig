#!/usr/bin/env bash
set -euo pipefail

PROJECT="nixner"
EMAIL="marius.niveri@gmail.com"
CHANNEL_NAME_DISPLAY="Marius Email"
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

echo "==> Done! All brainix GCP alerting policies are reconciled."
