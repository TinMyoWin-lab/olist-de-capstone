# olist-de-capstone

Course workspace and capstone project for Data Engineering Fundamentals: a batch pipeline on the Olist Brazilian e-commerce dataset, from raw CSVs to a star schema in PostgreSQL, orchestrated with Airflow.

## Layout

| Path | Contents |
|---|---|
| `scripts/` | `etl_pipeline.py` (incremental ETL), `validate.py` (validation layer), `make_bad_files.py` (corrupted files to test it), `config.py` (shared settings) |
| `sql/raw/` | DDL and load script for the raw Olist tables |
| `sql/staging/` | Raw to staging procedures |
| `sql/dw/` | Star schema SQL |
| `homework/week-NN/` | Weekly homework, SQL and Python |
| `airflow/` | `docker-compose.yaml`, `dags/`, `plugins/`, `config/` |
| `tests/` | pytest tests |
| `docs/architecture.md` | Dataset, business question and pipeline output |

Not committed: `data/` (Olist CSVs in `data/raw/`, results in `data/output/`), `class/` (course material), `notes/`, `practice/` and `logs/`.

## Setup

```bash
uv venv --python 3.12 && uv pip install -r requirements.txt
cp .env.example .env    # then fill in the database credentials
```

Download "Brazilian E-Commerce Public Dataset by Olist" from Kaggle and unzip the 9 CSVs into `data/raw/`. Load them into the `raw` schema of `olist_dw`, then create the staging procedures:

```bash
PGOPTIONS="-c search_path=raw" psql -d olist_dw -f sql/raw/00_create_and_load_source_tables.sql
psql -d olist_dw -f sql/staging/01_raw_to_staging_procedures.sql
```

## Run

Run everything from the project root:

```bash
.venv/bin/python homework/week-08/week8_dw_etl.py   # creates and loads the star schema
.venv/bin/python scripts/etl_pipeline.py            # incremental load: orders, items, reviews
.venv/bin/python scripts/validate.py                # validation gates
.venv/bin/pytest
```

### Airflow

```bash
cd airflow
docker compose up airflow-init    # first time only
docker compose up -d              # UI on http://localhost:8080, needs about 4 GB of free RAM
```

`docker-compose.yaml` is the official file. `docker-compose.override.yaml` adds this project: `scripts/`, `data/` and `logs/` are mounted under `/opt/airflow/project`. The containers read the database settings from `airflow/.env`; use `DB_HOST=host.docker.internal` there to reach PostgreSQL on the host. In a task, run the pipeline with:

```bash
python /opt/airflow/project/scripts/etl_pipeline.py
```
