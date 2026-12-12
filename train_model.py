import os
import joblib
import pandas as pd
import psycopg2
from dotenv import load_dotenv
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import RandomForestClassifier, RandomForestRegressor
from sklearn.metrics import classification_report, mean_absolute_error, roc_auc_score
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder

load_dotenv()
DATABASE_URL = os.environ["DATABASE_URL"]
MODEL_VERSION = "rf_dual_v1"
MIN_TRAINING_ROWS = 100

FEATURE_QUERY = """
SELECT
    eva_no,
    SPLIT_PART(train_name, ' ', 1) AS train_category,
    train_name,
    planned_dep,
    EXTRACT(HOUR FROM planned_dep) AS hour_of_day,
    EXTRACT(DOW FROM planned_dep) AS day_of_week,
    CASE WHEN planned_platform IS DISTINCT FROM actual_platform THEN 1 ELSE 0 END AS platform_changed,
    COALESCE(
        AVG(delay_min) OVER (
            PARTITION BY eva_no
            ORDER BY planned_dep
            RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
        ),
        0
    ) AS rolling_1h_station_delay,
    delay_min,
    is_cancelled,
    CASE WHEN is_cancelled OR delay_min >= 6 THEN 1 ELSE 0 END AS target_disrupted
FROM fact_train_stops
WHERE planned_dep < NOW() - INTERVAL '15 minutes'
  AND planned_dep >= NOW() - INTERVAL '60 days'
ORDER BY planned_dep ASC;
"""


def get_last_promoted_mae(conn):
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT mae_min
            FROM ops_model_metrics
            WHERE promoted = TRUE
            ORDER BY trained_at DESC
            LIMIT 1;
            """
        )
        row = cur.fetchone()
        return float(row[0]) if row else None


def log_metrics(conn, rows_used, roc_auc, mae, bias, promoted, notes):
    with conn:
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO ops_model_metrics (
                    model_version, rows_used, roc_auc, mae_min, bias_min, promoted, notes
                )
                VALUES (%s, %s, %s, %s, %s, %s, %s);
                """,
                (
                    MODEL_VERSION,
                    int(rows_used),
                    round(float(roc_auc), 3) if roc_auc is not None else None,
                    round(float(mae), 2),
                    round(float(bias), 2),
                    bool(promoted),
                    notes,
                ),
            )


def train():
    conn = psycopg2.connect(DATABASE_URL)
    df = pd.read_sql(FEATURE_QUERY, conn)

    if len(df) < MIN_TRAINING_ROWS:
        print(f"Only {len(df)} completed stops found (min {MIN_TRAINING_ROWS}). Skipping retrain.")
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
    cat_cols = ["eva_no", "train_category", "train_name"]
    num_cols = ["hour_of_day", "day_of_week", "platform_changed", "rolling_1h_station_delay"]

    def build_preprocessor():
        return ColumnTransformer(
            transformers=[
                ("cat", OneHotEncoder(handle_unknown="ignore"), cat_cols),
                ("num", "passthrough", num_cols),
            ]
        )

    # --- 1. Train Disruption Risk Classifier (Strict Chronological 80/20 Split) ---
    X = df[features]
    y = df["target_disrupted"]
    split_idx = int(len(df) * 0.8)
    X_train, X_test = X.iloc[:split_idx], X.iloc[split_idx:]
    y_train, y_test = y.iloc[:split_idx], y.iloc[split_idx:]

    clf_model = Pipeline(
        steps=[
            ("prep", build_preprocessor()),
            (
                "clf",
                RandomForestClassifier(
                    n_estimators=150,
                    max_depth=10,
                    class_weight="balanced",
                    random_state=42,
                ),
            ),
        ]
    )
    clf_model.fit(X_train, y_train)
    y_pred = clf_model.predict(X_test)
    y_probs = clf_model.predict_proba(X_test)[:, 1]
    roc_auc = float(roc_auc_score(y_test, y_probs)) if y_test.nunique() > 1 else None

    print(f"\n--- Disruption Classifier ({len(df)} rows) ---")
    print(classification_report(y_test, y_pred, zero_division=0))
    if roc_auc is not None:
        print(f"ROC-AUC: {roc_auc:.3f}")

    # --- 2. Train Delay Duration Regressor (Non-Cancelled Trains) ---
    df_reg = df[~df["is_cancelled"]].copy()
    if len(df_reg) < 50:
        print("Not enough non-cancelled rows to train regressor. Skipping.")
        conn.close()
        return

    X_reg = df_reg[features]
    y_reg = df_reg["delay_min"].clip(lower=0)
    reg_split = int(len(df_reg) * 0.8)
    X_reg_train, X_reg_test = X_reg.iloc[:reg_split], X_reg.iloc[reg_split:]
    y_reg_train, y_reg_test = y_reg.iloc[:reg_split], y_reg.iloc[reg_split:]

    reg_model = Pipeline(
        steps=[
            ("prep", build_preprocessor()),
            (
                "reg",
                RandomForestRegressor(
                    n_estimators=150,
                    max_depth=10,
                    random_state=42,
                ),
            ),
        ]
    )
    reg_model.fit(X_reg_train, y_reg_train)
    reg_preds = reg_model.predict(X_reg_test)
    mae = float(mean_absolute_error(y_reg_test, reg_preds))
    bias = float((reg_preds - y_reg_test).mean())

    print(f"\n--- Delay Duration Regressor ({len(df_reg)} rows) ---")
    print(f"MAE:  {mae:.2f} min")
    print(f"Bias: {bias:+.2f} min")

    # --- 3. Champion vs. Challenger Quality Gate ---
    prev_mae = get_last_promoted_mae(conn)
    models_missing = not (
        os.path.exists("rail_delay_model.joblib")
        and os.path.exists("rail_delay_regressor.joblib")
    )

    if prev_mae is None or models_missing:
        promoted = True
        notes = "Initial baseline promotion"
    elif mae <= (prev_mae * 1.25 + 1.0):
        promoted = True
        notes = f"Promoted (prev MAE: {prev_mae:.2f} -> new MAE: {mae:.2f})"
    else:
        promoted = False
        notes = f"Rejected by quality gate (prev MAE: {prev_mae:.2f} vs new MAE: {mae:.2f})"

    if promoted:
        joblib.dump(clf_model, "rail_delay_model.joblib")
        joblib.dump(reg_model, "rail_delay_regressor.joblib")
        print(f"PROMOTED & SAVED: {notes}")
    else:
        print(f"SKIPPED SAVE: {notes}")

    log_metrics(conn, len(df), roc_auc, mae, bias, promoted, notes)
    conn.close()


if __name__ == "__main__":
    train()