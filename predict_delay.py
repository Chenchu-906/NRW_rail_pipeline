import os
import joblib
import numpy as np
import pandas as pd
import psycopg2
from dotenv import load_dotenv
from psycopg2.extras import execute_values

load_dotenv()
DATABASE_URL = os.environ["DATABASE_URL"]

FEATURES = [
    "eva_no",
    "train_category",
    "train_name",
    "hour_of_day",
    "day_of_week",
    "is_weekend",
    "platform_changed",
    "rolling_1h_station_delay",
    "rolling_1h_line_delay",
    "rolling_1h_cancel_rate",
    "network_1h_delay",
    "trains_last_1h",
]

UPCOMING_QUERY = """
WITH recent_stops AS (
    SELECT eva_no, train_name, delay_min, is_cancelled
    FROM fact_train_stops
    WHERE planned_dep BETWEEN NOW() - INTERVAL '60 minutes' AND NOW()
),
station_congestion AS (
    SELECT
        eva_no,
        COALESCE(AVG(CASE WHEN NOT is_cancelled THEN delay_min END), 0) AS rolling_1h_station_delay,
        COALESCE(AVG(CASE WHEN is_cancelled THEN 1.0 ELSE 0.0 END), 0) AS rolling_1h_cancel_rate,
        COUNT(*) AS trains_last_1h
    FROM recent_stops
    GROUP BY eva_no
),
line_congestion AS (
    SELECT
        train_name,
        COALESCE(AVG(CASE WHEN NOT is_cancelled THEN delay_min END), 0) AS rolling_1h_line_delay
    FROM recent_stops
    GROUP BY train_name
),
network_congestion AS (
    SELECT
        COALESCE(AVG(CASE WHEN NOT is_cancelled THEN delay_min END), 0) AS network_1h_delay
    FROM recent_stops
)
SELECT
    f.stop_id,
    f.eva_no,
    SPLIT_PART(f.train_name, ' ', 1) AS train_category,
    f.train_name,
    COALESCE(f.destination, 'Unknown') AS destination,
    f.planned_dep,
    EXTRACT(HOUR FROM f.planned_dep)::INT AS hour_of_day,
    EXTRACT(DOW FROM f.planned_dep)::INT AS day_of_week,
    CASE WHEN EXTRACT(DOW FROM f.planned_dep) IN (0, 6) THEN 1 ELSE 0 END AS is_weekend,
    CASE WHEN f.planned_platform IS DISTINCT FROM f.actual_platform THEN 1 ELSE 0 END AS platform_changed,
    COALESCE(sc.rolling_1h_station_delay, 0) AS rolling_1h_station_delay,
    COALESCE(lc.rolling_1h_line_delay, 0) AS rolling_1h_line_delay,
    COALESCE(sc.rolling_1h_cancel_rate, 0) AS rolling_1h_cancel_rate,
    COALESCE(nc.network_1h_delay, 0) AS network_1h_delay,
    COALESCE(sc.trains_last_1h, 0) AS trains_last_1h
FROM fact_train_stops f
LEFT JOIN station_congestion sc ON f.eva_no = sc.eva_no
LEFT JOIN line_congestion lc ON f.train_name = lc.train_name
CROSS JOIN network_congestion nc
WHERE f.planned_dep >= (NOW() AT TIME ZONE 'Europe/Berlin') - INTERVAL '15 minutes';
"""


def assign_risk_level(prob: float) -> str:
    if prob < 0.35:
        return "LOW"
    if prob < 0.65:
        return "MEDIUM"
    return "HIGH"


def score_upcoming() -> None:
    clf_model = joblib.load("rail_delay_model.joblib")
    reg_model = joblib.load("rail_delay_regressor.joblib")

    conn = psycopg2.connect(DATABASE_URL)
    try:
        df = pd.read_sql(UPCOMING_QUERY, conn)
        if df.empty:
            print("No upcoming stops found to score.")
            return

        probs = clf_model.predict_proba(df[FEATURES])[:, 1]
        est_delays = np.clip(reg_model.predict(df[FEATURES]), 0.0, None)

        df["delay_risk_prob"] = np.round(probs, 3)
        df["risk_level"] = df["delay_risk_prob"].apply(assign_risk_level)
        df["predicted_delay_min"] = np.round(est_delays, 1)

        rows = [
            (
                r.stop_id,
                r.eva_no,
                r.train_name,
                r.destination,
                r.planned_dep,
                float(r.delay_risk_prob),
                str(r.risk_level),
                float(r.predicted_delay_min),
            )
            for r in df.itertuples()
        ]

        upsert_sql = """
            INSERT INTO pred_train_risks (
                stop_id, eva_no, train_name, destination, planned_dep,
                delay_risk_prob, risk_level, predicted_delay_min
            )
            VALUES %s
            ON CONFLICT (stop_id) DO UPDATE SET
                destination = EXCLUDED.destination,
                delay_risk_prob = EXCLUDED.delay_risk_prob,
                risk_level = EXCLUDED.risk_level,
                predicted_delay_min = EXCLUDED.predicted_delay_min,
                scored_at = NOW();
        """
        with conn:
            with conn.cursor() as cur:
                execute_values(cur, upsert_sql, rows)

        print(f"Scored and upserted {len(rows)} upcoming departures.")
        print(
            df[
                [
                    "train_name",
                    "destination",
                    "planned_dep",
                    "predicted_delay_min",
                    "delay_risk_prob",
                    "risk_level",
                ]
            ]
            .head(10)
            .to_string(index=False)
        )
    finally:
        conn.close()


if __name__ == "__main__":
    score_upcoming()