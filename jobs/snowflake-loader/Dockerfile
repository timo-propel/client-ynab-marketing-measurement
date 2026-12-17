FROM python:3.13-slim

WORKDIR /app
COPY pipelines/snowflake/requirements.txt .
RUN pip install --no-cache-dir --requirement requirements.txt
COPY pipelines/snowflake/field_lists.py pipelines/snowflake/tables.py pipelines/snowflake/warehouse.py \
     pipelines/snowflake/snowflake_loader.py pipelines/snowflake/id_hashing.py \
     pipelines/snowflake/loads.yml pipelines/snowflake/source_schemas.json ./
COPY pipelines/snowflake/field_lists ./field_lists

USER 65532:65532
CMD ["python", "/app/snowflake_loader.py"]
