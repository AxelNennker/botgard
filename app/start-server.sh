#!/usr/bin/env bash
set -eo pipefail

export DJANGO_SETTINGS_MODULE="${DJANGO_SETTINGS_MODULE:-BotGard.settings}"

# check for existence of special env variable to run unittests
if [[ -n "${BOTGARD_RUN_TESTS:-}" ]]; then
  exec ./manage.py test
fi

INITIALIZATION_MARKER="/app/.botgard_initialized"

# Check if database migrations / demo data need to be run
if [[ -n "${POSTGRES_PASSWORD:-}" ]]; then
  echo "PostgreSQL detected: running migrations and configuration..."
  ./manage.py migrate
  ./manage.py botgard_update_config
  if [[ "${BOTGARD_LOAD_DEMO_DATA:-0}" == "1" || "${BOTGARD_LOAD_DEMO_DATA:-}" == "true" ]]; then
    ./manage.py botgard_demo_data
  fi
elif [[ ! -f "db.sqlite3" || ! -f "${INITIALIZATION_MARKER}" ]]; then
  echo "Initializing BotGard database (first-time setup)..."
  ./manage.py migrate
  ./manage.py botgard_update_config
  if [[ "${BOTGARD_LOAD_DEMO_DATA:-0}" == "1" || "${BOTGARD_LOAD_DEMO_DATA:-}" == "true" ]]; then
    echo "Populating sample / demo data..."
    ./manage.py botgard_demo_data
  fi
  touch "${INITIALIZATION_MARKER}"
else
  echo "BotGard database is already initialized. Skipping migration and demo-data steps."
fi

# Ensure static files are present (only collect if missing)
if [[ ! -d "static/admin" ]]; then
  echo "Collecting static files..."
  ./manage.py collectstatic --no-input
fi

# Create default superuser if requested and not already existing
if [[ -n "${DJANGO_SUPERUSER_USERNAME:-}" && -n "${DJANGO_SUPERUSER_PASSWORD:-}" ]]; then
  python - <<'PYEOF'
import os
import django

django.setup()
from django.contrib.auth import get_user_model

User = get_user_model()
username = os.environ['DJANGO_SUPERUSER_USERNAME']
password = os.environ['DJANGO_SUPERUSER_PASSWORD']
email = os.environ.get('DJANGO_SUPERUSER_EMAIL', 'admin@example.com')

user = User.objects.filter(username=username).first()
if not user:
    User.objects.create_superuser(username=username, password=password, email=email)
    print(f"Superuser '{username}' created successfully.")
else:
    user.set_password(password)
    user.email = email
    user.is_staff = True
    user.is_superuser = True
    user.save()
    print(f"Superuser '{username}' updated successfully.")
PYEOF
fi

NUM_GUNICORN_WORKERS="${NUM_GUNICORN_WORKERS:-1}"
NUM_GUNICORN_THREADS="${NUM_GUNICORN_THREADS:-8}"

# Run server (defaulting to 0.0.0.0:8000 for Docker port forwarding)
BIND_ADDRESS="${GUNICORN_BIND:-0.0.0.0:8000}"
echo "Starting BotGard Gunicorn server on ${BIND_ADDRESS}..."
exec gunicorn -b "${BIND_ADDRESS}" --timeout 600 \
  --workers "${NUM_GUNICORN_WORKERS}" \
  --threads "${NUM_GUNICORN_THREADS}" \
  BotGard.wsgi
