# Single service: FastAPI serves both the API and the web client, so there is
# one container, one URL, and no CORS to configure.
FROM python:3.12-slim

# Bytecode caching is pointless in a container that starts once; unbuffered
# output means logs actually reach the platform's log viewer.
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# Requirements first: this layer caches independently of source changes, so
# editing a route doesn't reinstall cryptography.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY backend/ ./backend/

# Don't run as root.
RUN useradd --create-home --uid 10001 tethr && chown -R tethr:tethr /app
USER tethr

WORKDIR /app/backend

# Most platforms inject PORT. Default to 8000 for `docker run` with no env.
ENV PORT=8000
EXPOSE 8000

# Shell form so ${PORT} is expanded. One worker: the rate limiter keeps its
# window in process memory, so multiple workers would each allow the full
# allowance. See rate_limit.py before raising this.
CMD uvicorn app:app --host 0.0.0.0 --port ${PORT} --workers 1
