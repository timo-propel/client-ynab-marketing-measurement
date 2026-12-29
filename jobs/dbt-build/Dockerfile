FROM python:3.12-slim

ENV DBT_SEND_ANONYMOUS_USAGE_STATS=false DBT_LOG_PATH=/tmp/dbt-logs HOME=/tmp
WORKDIR /app
COPY dbt/requirements.txt dbt/constraints.txt ./
RUN pip install --no-cache-dir --requirement requirements.txt
COPY dbt/dbt_project.yml ./dbt/
COPY dbt/macros ./dbt/macros
COPY dbt/models ./dbt/models
COPY dbt/seeds ./dbt/seeds
COPY dbt/tests ./dbt/tests
COPY jobs/dbt-build/profiles.yml ./dbt/profiles.yml
COPY jobs/dbt-build/dbt_build.py ./

USER 65532:65532
CMD ["python", "/app/dbt_build.py"]
