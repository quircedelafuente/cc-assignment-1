# syntax=docker/dockerfile:1

# ---- Stage 1: build --------------------------------------------------------------
# Resolve and install the dependencies into a self-contained virtual environment.
# Everything this stage needs only to *install* (pip's download cache, wheel metadata,
# the requirements file) stays behind when the final stage is assembled.
FROM python:3.12.12-slim-bookworm AS build

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1

# --without-pip: the base image's pip installs *into* the venv from outside, so the venv
# that is copied to the runtime stage holds the application's dependencies and nothing
# else - no second copy of pip, no pip bytecode, no download cache.
RUN python -m venv --without-pip /opt/venv

# Dependencies first: this layer is reused as long as requirements.txt is unchanged.
COPY requirements.txt .
RUN pip --python /opt/venv/bin/python install -r requirements.txt

# ---- Stage 2: runtime ------------------------------------------------------------
FROM python:3.12.12-slim-bookworm AS runtime

# An unprivileged user with a fixed uid, created *before* the data directory so the
# directory (and therefore a fresh named volume mounted on it) is owned by that user.
RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app \
 && mkdir -p /data \
 && chown app:app /data

# Only the installed environment crosses over from the build stage.
COPY --from=build /opt/venv /opt/venv

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    GREETING="Hello from the container" \
    DATA_DIR=/data \
    PORT=8000

WORKDIR /app
# Source last: it changes most often, so editing it rebuilds only this layer.
COPY --chown=app:app app.py .

USER app

VOLUME ["/data"]
EXPOSE 8000

CMD ["python", "app.py"]
