FROM python:3.12-slim

ARG GIT_SHA
ARG RELEASE_ID
ARG BUILD_TIMESTAMP
ARG SOURCE_REPO
LABEL org.opencontainers.image.revision=$GIT_SHA \
  org.opencontainers.image.source=$SOURCE_REPO \
  org.opencontainers.image.created=$BUILD_TIMESTAMP \
  org.opencontainers.image.version=$RELEASE_ID

WORKDIR /app

RUN test -n "$GIT_SHA" && test "${#GIT_SHA}" -eq 40 \
  && test -n "$RELEASE_ID" && test -n "$BUILD_TIMESTAMP" && test -n "$SOURCE_REPO"

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY . .
RUN printf '{"git_sha":"%s","dirty":false,"release_id":"%s","built_at":"%s"}\n' \
  "$GIT_SHA" "$RELEASE_ID" "$BUILD_TIMESTAMP" > /app/build-info.json

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
