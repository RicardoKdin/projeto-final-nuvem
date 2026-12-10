#!/usr/bin/env bash
# Executado na EC2 via SSH.
# Utiliza PostgreSQL local persistente em Docker Compose.
set -euo pipefail

IMAGE="${1:?Informe a imagem da aplicacao}"
REGISTRY="${2:?Informe o registry ECR}"

PROJECT_DIR="$HOME/projeto-final-nuvem"
COMPOSE_FILE="compose.prod.yaml"
ENV_FILE=".env.prod"
NAME="projeto-final-nuvem"
DB_CONTAINER="projeto-postgres"

trap 'docker logout "$REGISTRY" >/dev/null 2>&1 || true' EXIT

cd "$PROJECT_DIR"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Arquivo $ENV_FILE nao encontrado na EC2" >&2
  exit 1
fi

chmod 600 "$ENV_FILE"

echo "Validando configuracao do Docker Compose"
docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" config --quiet

echo "Iniciando PostgreSQL persistente"
docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" up -d db

echo "Aguardando PostgreSQL ficar healthy"
DB_READY=false
for attempt in {1..30}; do
  STATUS=$(docker inspect --format '{{.State.Health.Status}}' "$DB_CONTAINER" 2>/dev/null || true)
  if [[ "$STATUS" == "healthy" ]]; then
    DB_READY=true
    break
  fi
  sleep 2
done

if [[ "$DB_READY" != true ]]; then
  echo "PostgreSQL nao ficou healthy" >&2
  docker logs --tail 80 "$DB_CONTAINER" >&2
  exit 1
fi

echo "Baixando imagem testada: $IMAGE"
APP_IMAGE="$IMAGE" docker compose --env-file "$ENV_FILE" \
  -f "$COMPOSE_FILE" pull app

# Remove somente o container antigo da API, nunca o banco ou seu volume.
docker rm -f "$NAME" 2>/dev/null || true

echo "Iniciando nova versao da API"
APP_IMAGE="$IMAGE" docker compose --env-file "$ENV_FILE" \
  -f "$COMPOSE_FILE" up -d --no-deps app

echo "Aguardando health check da API"
for attempt in {1..50}; do
  if curl -fsS --max-time 7 http://127.0.0.1:8000/health; then
    echo
    echo "Deploy confirmado: API conectada ao PostgreSQL local."
    exit 0
  fi
  sleep 2
done

echo "Falha no health check da API" >&2
docker logs --tail 80 "$NAME" >&2
exit 1
