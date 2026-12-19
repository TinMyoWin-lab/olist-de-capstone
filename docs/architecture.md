# Architecture

## Dataset
Olist Brazilian E-Commerce (Kaggle)

## Source
9 CSV files, 2016–2018, ~100k orders

## Business question
The operations manager at Olist asks:

1. Do late deliveries lead to lower review scores?
2. Which customer states and sellers have the most late deliveries?

They need this to decide where to fix delivery first.

An order is **late** when it was delivered after the estimated delivery date. Only delivered orders are counted.

## Pipeline
```text
CSV files -> staging -> dw (star schema)
```
`scripts/etl_pipeline.py` loads only new rows. Orders and reviews have separate watermarks, because a review arrives days after its order. Quality gates check the files, the cleaned rows and the final load. Airflow will run the pipeline every day.

## Output of the pipeline
The star schema in the `dw` schema of PostgreSQL:

| Table | Used for |
|---|---|
| `fact_order_items` | Delivered date and estimated date |
| `fact_reviews` | Review score, joined on `order_id` |
| `dim_customer` | Customer state |
| `dim_seller` | Seller |
| `dim_date` | Trend by month |

First result, from 96,470 delivered orders:

| Delivery | Orders | Average score | 1-2 star reviews |
|---|---|---|---|
| On time | 89,936 | 4.29 | 9.3% |
| Late | 6,534 (6.8%) | 2.27 | 62.4% |

Late orders get much lower scores. This shows a link, not proof that lateness is the only cause.

## Next steps
- Build the Airflow DAG.
- Build a dashboard with late deliveries by state, seller and month.
