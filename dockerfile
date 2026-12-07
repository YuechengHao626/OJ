FROM public.ecr.aws/docker/library/python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY pyproject.toml ./
RUN python -c 'import tomllib; print(*tomllib.load(open("pyproject.toml", "rb"))["project"]["dependencies"], sep="\n")' > /tmp/requirements.txt \
    && pip install --no-cache-dir -r /tmp/requirements.txt

COPY app ./app
COPY run.py ./run.py

EXPOSE 8080
CMD ["gunicorn", "-b", "0.0.0.0:8080", "--worker-class", "gthread", "--workers", "2", "--threads", "16", "--timeout", "60", "run:app"]
