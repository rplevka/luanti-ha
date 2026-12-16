FROM python:3.12-slim

WORKDIR /app

ENV DB_PATH=/data/bridge.db PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1

COPY pyproject.toml README.md ./
COPY src ./src

RUN pip install --no-cache-dir . && mkdir -p /data

EXPOSE 8080

CMD ["uvicorn", "luanti_bridge.main:app", "--host", "0.0.0.0", "--port", "8080"]
