#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# set-local-creds.sh — Fetch Foundry + App Insights credentials from the
# deployed BillDev stack and pipe them into the Aspire AppHost's
# user-secrets store so local runs can hit the real LLMs.
#
# Usage:
#   ./scripts/set-local-creds.sh
#   ./scripts/set-local-creds.sh --model gpt-4o
#
# Lifecycle: routine — safe to re-run; overwrites the AppHost user-secrets.
#
# Every az call pins --subscription explicitly; never relies on the
# current-az-context being set correctly.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${REPO_ROOT}/scripts/deploy-config.sh"
APPHOST_PROJECT="${REPO_ROOT}/aspire/MovieRatingAgent.AppHost"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Copy the deployed stack's Foundry endpoint, key and model, plus the App
Insights connection string, into the Aspire AppHost user-secrets.
Lifecycle: routine — safe to re-run; overwrites the AppHost user-secrets.

Options:
  --model <id>   Foundry deployment to use locally (default: the deployed
                 Function App's Foundry__ModelId setting)
  -h, --help     Show this help

Environment variables:
  FOUNDRY_MODEL_ID       Same as --model; the flag wins if both are set
  AZURE_SUBSCRIPTION_ID  Target subscription (default from deploy-config.sh)

Examples:
  $(basename "$0")
  $(basename "$0") --model gpt-4o
EOF
  exit "${1:-0}"
}

MODEL_ID="${FOUNDRY_MODEL_ID:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)        [[ $# -ge 2 ]] || { echo "Error: --model needs a value" >&2; usage 1; }
                    MODEL_ID="$2"; shift 2 ;;
    -h|--help|help) usage ;;
    *)              echo "Error: unknown option '$1'" >&2; usage 1 ;;
  esac
done

if ! az account show --subscription "$AZURE_SUBSCRIPTION_ID" --query id -o tsv >/dev/null 2>&1; then
  echo "==> ERROR: cannot access subscription ${AZURE_SUBSCRIPTION_ID} (${AZURE_SUBSCRIPTION_NAME:-?})."
  echo "    Run 'az login' first."
  exit 1
fi

echo "==> Fetching Foundry credentials from ${AZURE_SUBSCRIPTION_NAME:-$AZURE_SUBSCRIPTION_ID}..."
ENDPOINT="$(az cognitiveservices account show \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --name "${AI_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query properties.endpoint -o tsv)"
API_KEY="$(az cognitiveservices account keys list \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --name "${AI_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query key1 -o tsv)"

echo "    Endpoint: ${ENDPOINT}"

# Default to whatever model the deployed Function App uses, so local runs
# only ask for deployments that exist (see defaultModelId in infra/main.bicepparam).
if [[ -z "$MODEL_ID" ]]; then
  MODEL_ID="$(az functionapp config appsettings list \
    --subscription "$AZURE_SUBSCRIPTION_ID" \
    --name "${FUNCTION_APP}" \
    --resource-group "${RESOURCE_GROUP}" \
    --query "[?name=='Foundry__ModelId'].value | [0]" -o tsv)"
fi
if [[ -z "$MODEL_ID" ]]; then
  echo "==> ERROR: could not read Foundry__ModelId from ${FUNCTION_APP}."
  echo "    Pass --model <deployment-name> (e.g. gpt-4o-mini)."
  exit 1
fi

echo "    Model:    ${MODEL_ID}"

echo "==> Fetching Application Insights connection string..."
APPI_CONN_STR="$(az monitor app-insights component show \
  --subscription "$AZURE_SUBSCRIPTION_ID" \
  --app "${APPI_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query connectionString -o tsv 2>/dev/null)" || true

echo "==> Setting user secrets for Aspire AppHost..."
dotnet user-secrets set "Parameters:foundry-endpoint" "${ENDPOINT}" --project "${APPHOST_PROJECT}"
dotnet user-secrets set "Parameters:foundry-apikey" "${API_KEY}" --project "${APPHOST_PROJECT}"
dotnet user-secrets set "Parameters:foundry-modelid" "${MODEL_ID}" --project "${APPHOST_PROJECT}"

if [[ -n "$APPI_CONN_STR" ]]; then
  dotnet user-secrets set "APPLICATIONINSIGHTS_CONNECTION_STRING" "${APPI_CONN_STR}" --project "${APPHOST_PROJECT}"
fi

echo "==> Done."
