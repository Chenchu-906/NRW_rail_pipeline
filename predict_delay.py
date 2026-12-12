import os
import joblib
import pandas as pd
import psycopg2
from dotenv import load_dotenv
from psycopg2.extras import execute_values

load_dotenv()
DATABASE_URL = os.environ["DATABASE_URL"]

UPCOMING_QUERY = """
WITH station_congestion AS (
    SELECT 
        eva_no,
        COALESCE(AVG(delay_min), 0) AS current_1h_delay
    FROM fact_train_stops
    WHERE planned_dep BETWEEN NOW() - INTERVAL '60 minutes' AND NOW()
    GROUP BY eva_no
)
SELECT
    f.stop_id,
    f.eva_no,
    s.station_name,
    SPLIT_PART(f.train_name, ' ', 1) AS train_category,
    f.train_name,
    COALESCE(f.destination, 'Unknown') AS destination,
    f.planned_dep,
    EXTRACT(HOUR FROM f.planned_dep) AS hour_of_day,
    EXTRACT(DOW FROM f.planned_dep) AS day_of_week,
    CASE WHEN f.planned_platform IS DISTINCT FROM f.actual_platform THEN 1 ELSE 0 END AS platform_changed,
    COALESCE(sc.current_1h_delay, 0) AS rolling_1h_station_delay
FROM fact_train_stops f
JOIN dim_stations s ON f.eva_no = s.eva_no
LEFT JOIN station_congestion sc ON f.eva_no = sc.eva_no
WHERE f.planned_dep >= NOW() - INTERVAL '15 minutes';
"""


def assign_risk_level(prob: float) -> str:
    if prob < 0.35:
        return "LOW"
    elif prob < 0.65:
        return "MEDIUM"
    else:
        return "HIGH"


def score_upcoming():
    conn = psycopg2.connect(DATABASE_URL)
    df = pd.read_sql(UPCOMING_QUERY, conn)

    if df.empty:
        print("No upcoming stops found to score.")
        conn.close()
        return

    features = [
        "eva_no",
        "train_category",
        "train_name",
        "hour_of_day",
        "day_of_week",
        "platform_changed",
        "rolling_1h_station_delay",
    ]

    # 1. Load trained model
    # 1. Load trained model (retrain automatically if sklearn version differs)
    try:
        model = joblib.load("rail_delay_model.joblib")
        reg_model = joblib.load("rail_delay_regressor.joblib")
    except (FileNotFoundError, TypeError, ValueError):
        from train_model import train
        train()
        model = joblib.load("rail_delay_model.joblib")
        reg_model = joblib.load("rail_delay_regressor.joblib")

    probs = model.predict_proba(df[features])[:, 1]
    df["delay_risk_prob"] = probs.round(3)
    df["risk_level"] = df["delay_risk_prob"].apply(assign_risk_level)
    df["predicted_delay_min"] = reg_model.predict(df[features]).clip(min=0).round(1)

    # 4. Build list of tuples for database UPSERT
    rows = [
        (
            r.stop_id,
            r.eva_no,
            r.train_name,
            r.planned_dep,
            r.destination,
            float(r.delay_risk_prob),
            str(r.risk_level),
            float(r.predicted_delay_min),
        )
        for r in df.itertuples()
    ]

    upsert_sql = """
                 INSERT INTO pred_train_risks (stop_id, eva_no, train_name, planned_dep, destination,
                                               delay_risk_prob, risk_level, predicted_delay_min)
                 VALUES %s ON CONFLICT (stop_id) DO \
                 UPDATE SET
                     destination = EXCLUDED.destination, 
                     delay_risk_prob = EXCLUDED.delay_risk_prob,
                     risk_level = EXCLUDED.risk_level,
                     predicted_delay_min = EXCLUDED.predicted_delay_min,
                     scored_at = NOW();
                 """

    with conn:
        with conn.cursor() as cur:
            execute_values(cur, upsert_sql, rows)

    print(f"Scored and upserted {len(rows)} upcoming train departures:")
    print(
        df[
            [
                "station_name",
                "train_name",
                "destination",
                "planned_dep",
                "delay_risk_prob",
                "risk_level",
                "predicted_delay_min",
            ]
        ]
        .head(10)
        .to_string(index=False)
    )
    conn.close()


if __name__ == "__main__":
    score_upcoming()