from pathlib import Path
import json
import os

import pandas as pd
import requests
from dotenv import load_dotenv

BASE_DIR = Path(__file__).resolve().parents[2]
load_dotenv(BASE_DIR/".env")

DATA_DIR = BASE_DIR / os.environ["DATA_DIR"]
OUTPUT_DIR = BASE_DIR / os.environ["OUTPUT_DIR"]
EXCHANGE_API_KEY = os.environ["EXCHANGE_API_KEY"]
EXCHANGE_API_URL = "https://v6.exchangerate-api.com/v6"

ITEMS_CSV = DATA_DIR / "olist_order_items_dataset.csv"
FAILED_FILE = OUTPUT_DIR / "failed_currencies.json"

CURRENCIES = {
    "us_dollar": "USD",
    "thai_baht": "THB",
    "euro": "EUR",
    "japanese_yen": "JPY", #wrong with XYZ 
}


def get_rate(code):
    url = f"{EXCHANGE_API_URL}/{EXCHANGE_API_KEY}/pair/BRL/{code}"
    try:
        response = requests.get(url,timeout=10)
    except requests.RequestException as exc:
        raise RuntimeError(type(exc).__name__) from None

    try:
        data = response.json()
    except ValueError:
        raise RuntimeError(f"HTTP {response.status_code}: invalid JSON") from None

    if data.get("result") != "success":
        reason = data.get("error-type","unknown API error")
        raise RuntimeError(reason)

    return data["conversion_rate"]


def main():
    OUTPUT_DIR.mkdir(parents=True,exist_ok=True)
    items = pd.read_csv(ITEMS_CSV)

    if FAILED_FILE.exists():
        names = list(json.loads(FAILED_FILE.read_text(encoding="utf-8")))
        print("Retrying:",", ".join(names))
    else:
        names = list(CURRENCIES)

    ok = 0
    failed = {}
    for name in names:
        code = CURRENCIES[name]
        try:
            rate = get_rate(code)
            converted = items.copy()
            converted[f"price_{code.lower()}"] = converted["price"] * rate
            target = OUTPUT_DIR / f"order_items_{name}.parquet"
            converted.to_parquet(target,index=False)
        except Exception as exc:
            failed[name] = str(exc)
            print(f"FAIL {name} ({code}) : {exc}")
        else:
            ok +=1
            print(f"OK  {name} ({code}) : {target.name}")

    print(f"OK:  {ok} FAILED: {len(failed)}")

    if failed:
        FAILED_FILE.write_text(json.dumps(failed,indent=2),encoding="utf-8")
    elif FAILED_FILE.exists():
        FAILED_FILE.unlink()

if __name__ == "__main__":
    main()