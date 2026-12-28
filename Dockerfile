# Stage 1 has a compiler to build the PostgreSQL driver. None of it ends up in the final image.
FROM python:3.12-slim@sha256:df5f432ededef71dda688441d1e57f631b2427541ac6cce5cf65da41745d3f76 AS build
RUN apt-get update && apt-get install --yes --no-install-recommends gcc libc6-dev libpq-dev
RUN python -m venv /venv
# Dependencies first: this layer stays cached until requirements.txt changes.
COPY requirements.txt .
RUN /venv/bin/pip install --no-cache-dir -r requirements.txt

# Stage 2 is what runs: Python, the finished packages and the app.
FROM python:3.12-slim@sha256:df5f432ededef71dda688441d1e57f631b2427541ac6cce5cf65da41745d3f76
RUN apt-get update \
  && apt-get install --yes --no-install-recommends libpq5 \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --system --uid 10001 appuser
ENV PATH=/venv/bin:$PATH PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /srv
COPY --from=build /venv /venv
COPY app ./app
USER appuser
EXPOSE 8000
CMD ["uvicorn", "--factory", "app.api:create_app", "--host", "0.0.0.0", "--port", "8000"]
