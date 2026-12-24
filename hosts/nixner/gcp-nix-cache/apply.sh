#!/usr/bin/env bash
# Reconciles the storage of the Nix cache on nixner: the bucket, the service
# account that may use it, and that account's HMAC key (niks3 speaks S3).
# Run inside the NixConfig devShell; needs `nix` and `jq` in PATH.
set -euo pipefail

PROJECT="nixner"
REGION="europe-west1"
BUCKET="gs://nixner-nix-cache"
ACCOUNT_NAME="nix-cache"
ACCOUNT="$ACCOUNT_NAME@$PROJECT.iam.gserviceaccount.com"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS_DIR="$(cd "$SCRIPT_DIR/../../../secrets" && pwd)"
ACCESS_KEY_FILE="$SECRETS_DIR/nix-cache-s3-access-key.age"
SECRET_KEY_FILE="$SECRETS_DIR/nix-cache-s3-secret-key.age"

# Encrypts stdin for the recipients that secrets.nix lists for this file
encrypt() {
  local file="$1" recipients
  recipients=$(nix eval --raw --file "$SECRETS_DIR/secrets.nix" \
    --apply "s: builtins.concatStringsSep \"\n\" s.\"$(basename "$file")\".publicKeys")
  nix run nixpkgs#age -- --encrypt --recipients-file <(printf '%s\n' "$recipients") --output "$file"
}

echo "==> Ensuring bucket $BUCKET"
if ! gcloud storage buckets describe "$BUCKET" --project="$PROJECT" >/dev/null 2>&1; then
  gcloud storage buckets create "$BUCKET" \
    --project="$PROJECT" \
    --location="$REGION" \
    --default-storage-class=STANDARD \
    --uniform-bucket-level-access \
    --public-access-prevention \
    --soft-delete-duration=0
fi
# Without soft delete: it would bill what the garbage collection removed for
# another week, and CI can rebuild everything in here.
gcloud storage buckets update "$BUCKET" \
  --project="$PROJECT" \
  --clear-soft-delete \
  --lifecycle-file="$SCRIPT_DIR/lifecycle.json" >/dev/null

echo "==> Ensuring service account $ACCOUNT"
if ! gcloud iam service-accounts describe "$ACCOUNT" --project="$PROJECT" >/dev/null 2>&1; then
  gcloud iam service-accounts create "$ACCOUNT_NAME" \
    --project="$PROJECT" \
    --display-name="niks3 (Nix cache on nixner)"
fi
# A new account takes a moment to become visible to Cloud Storage
for attempt in 1 2 3 4 5 6; do
  if gcloud storage buckets add-iam-policy-binding "$BUCKET" \
    --project="$PROJECT" \
    --member="serviceAccount:$ACCOUNT" \
    --role=roles/storage.objectAdmin >/dev/null 2>&1; then
    break
  fi
  if [ "$attempt" = 6 ]; then
    echo "Could not grant $ACCOUNT access to $BUCKET" >&2
    exit 1
  fi
  sleep 5
done

echo "==> Ensuring HMAC key"
if [ -e "$ACCESS_KEY_FILE" ] && [ -e "$SECRET_KEY_FILE" ]; then
  echo "Encrypted key exists. To rotate it, delete both nix-cache-s3-*.age files, run this again," \
    "deploy nixner and then deactivate the old key (gcloud storage hmac list)."
else
  # Google shows the secret only once, so it goes straight into the age files
  key=$(gcloud storage hmac create "$ACCOUNT" --project="$PROJECT" --format=json)
  jq -j '.metadata.accessId' <<<"$key" | encrypt "$ACCESS_KEY_FILE"
  jq -j '.secret' <<<"$key" | encrypt "$SECRET_KEY_FILE"
  echo "Created an HMAC key and encrypted it to secrets/nix-cache-s3-*.age"
fi

echo "==> Done"
