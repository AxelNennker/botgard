#!/usr/bin/env bash
set -eo pipefail

export DJANGO_SETTINGS_MODULE="${DJANGO_SETTINGS_MODULE:-BotGard.settings}"

./manage.py migrate
./manage.py botgard_update_config
./manage.py collectstatic --no-input

# check for existence of special env variable to run unittests
if [[ -n "${BOTGARD_RUN_TESTS:-}" ]]; then
  exec ./manage.py test
fi

# Populate demo data if requested
if [[ "${BOTGARD_LOAD_DEMO_DATA:-0}" == "1" || "${BOTGARD_LOAD_DEMO_DATA:-}" == "true" ]]; then
  echo "Populating sample / demo data..."
  ./manage.py botgard_demo_data
fi

# Create default superuser if requested and not already existing
if [[ -n "${DJANGO_SUPERUSER_USERNAME:-}" && -n "${DJANGO_SUPERUSER_PASSWORD:-}" ]]; then
  echo "Checking admin superuser '${DJANGO_SUPERUSER_USERNAME}'..."
  python - <<'EOF'
import os
import django

django.setup()
from django.contrib.auth import get_user_model

User = get_user_model()
username = os.environ['DJANGO_SUPERUSER_USERNAME']
password = os.environ['DJANGO_SUPERUSER_PASSWORD']
email = os.environ.get('DJANGO_SUPERUSER_EMAIL', 'admin@example.com')

if not User.objects.filter(username=username).exists():
    User.objects.create_superuser(username=username, password=password, email=email)
    print(f"Superuser '{username}' created successfully.")
else:
    print(f"Superuser '{username}' already exists.")
EOF
fi

# Run server (defaulting to 0.0.0.0:8000 for Docker port forwarding)
BIND_ADDRESS="${GUNICORN_BIND:-0.0.0.0:8000}"
echo "Starting BotGard Gunicorn server on ${BIND_ADDRESS}..."
exec gunicorn -b "${BIND_ADDRESS}" BotGard.wsgi
