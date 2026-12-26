FROM python:3.13-slim

WORKDIR /app
COPY pipelines/data_checks/requirements.txt .
RUN pip install --no-cache-dir --requirement requirements.txt
COPY pipelines/data_checks/data_checks.py pipelines/data_checks/checks.yml ./

USER 65532:65532
CMD ["python", "/app/data_checks.py"]
