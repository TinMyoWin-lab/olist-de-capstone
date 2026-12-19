import pandas as pd

from etl_pipeline import (build_review_fact, new_review_rows, new_watermark,
                          transform_reviews)


def raw_reviews(**changes):
    row = {
        "review_id": " r1 ",
        "order_id": "o1",
        "review_score": 5,
        "review_creation_date": "2018-01-10 00:00:00",
        "review_answer_timestamp": "2018-01-11 09:30:00",
    }
    return pd.DataFrame([{**row, **changes}])


def test_review_is_cleaned():
    df = transform_reviews(raw_reviews())

    assert df["review_id"][0] == "r1"
    assert df["review_creation_ts"][0] == pd.Timestamp("2018-01-10")


def test_bad_review_date_becomes_nat():
    df = transform_reviews(raw_reviews(review_creation_date="2018-13-45"))

    assert pd.isna(df["review_creation_ts"][0])


def test_only_reviews_after_the_watermark_are_new():
    reviews = transform_reviews(pd.concat([
        raw_reviews(review_id="old", review_answer_timestamp="2018-01-11 09:30:00"),
        raw_reviews(review_id="new", review_answer_timestamp="2018-01-11 09:30:01"),
    ], ignore_index=True))

    assert len(new_review_rows(reviews, None)) == 2
    assert list(new_review_rows(reviews, pd.Timestamp("2018-01-11 09:30:00"))["review_id"]) == ["new"]


def test_watermark_stays_when_nothing_is_new():
    before = pd.Timestamp("2018-01-11")

    assert new_watermark(pd.Series([], dtype="datetime64[ns]"), before) == before


def test_review_fact_finds_its_keys():
    reviews = transform_reviews(raw_reviews())
    orders = pd.DataFrame({"order_id": ["o1"], "customer_id": ["c1"]})
    lookups = {
        "customer": pd.DataFrame({"customer_id": ["c1"], "customer_key": [7]}),
        "date": pd.DataFrame({"full_date": ["2018-01-10"], "date_key": [20180110]}),
    }

    fact = build_review_fact(reviews, orders, lookups)

    assert len(fact) == 1
    assert fact["customer_key"][0] == 7
    assert fact["review_date_key"][0] == 20180110
