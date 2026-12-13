import argparse
import os
import joblib
import numpy as np
import pandas as pd
import psycopg2
from dotenv import load_dotenv
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import (
    HistGradientBoostingClassifier,
    HistGradientBoostingRegressor,
)
from sklearn.metrics import (
    classification_report,
    mean_absolute_error,
    roc_auc_score,
)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder

load_dotenv()
DATABASE_URL = os.environ["DATABASE_URL"]
MODEL_VERSION = "hgb_dual_v2"

CAT_COLS = ["eva_no", "train_category", "train_name"]
NUM_COLS = [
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
FEATURES = CAT_COLS + NUM_COLS

FEATURE_QUERY = """
SELECT
    stop_id,
    eva_no,
    SPLIT_PART(train_name, ' ', 1) AS train_category,
    train_name,
    planned_dep,
    EXTRACT(HOUR FROM planned_dep)::INT AS hour_of_day,
    EXTRACT(DOW FROM planned_dep)::INT AS day_of_week,
    CASE WHEN EXTRACT(DOW FROM planned_dep) IN (0, 6) THEN 1 ELSE 0 END AS is_weekend,
    CASE WHEN planned_platform IS DISTINCT FROM actual_platform THEN 1 ELSE 0 END AS platform_changed,
    COALESCE(
        AVG(CASE WHEN NOT is_cancelled THEN delay_min END) OVER (
            PARTITION BY eva_no
            ORDER BY planned_dep
            RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
        ), 0
    ) AS rolling_1h_station_delay,
    COALESCE(
        AVG(CASE WHEN NOT is_cancelled THEN delay_min END) OVER (
            PARTITION BY train_name
            ORDER BY planned_dep
            RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
        ), 0
    ) AS rolling_1h_line_delay,
    COALESCE(
        AVG(CASE WHEN is_cancelled THEN 1.0 ELSE 0.0 END) OVER (
            PARTITION BY eva_no
            ORDER BY planned_dep
            RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
        ), 0
    ) AS rolling_1h_cancel_rate,
    COALESCE(
        AVG(CASE WHEN NOT is_cancelled THEN delay_min END) OVER (
            ORDER BY planned_dep
            RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
        ), 0
    ) AS network_1h_delay,
    COUNT(*) OVER (
        PARTITION BY eva_no
        ORDER BY planned_dep
        RANGE BETWEEN INTERVAL '60 minutes' PRECEDING AND INTERVAL '1 minute' PRECEDING
    ) AS trains_last_1h,
    delay_min,
    is_cancelled,
    CASE WHEN is_cancelled OR delay_min >= 6 THEN 1 ELSE 0 END AS target_disrupted
FROM fact_train_stops
WHERE planned_dep >= NOW() - INTERVAL '60 days'
  AND planned_dep < NOW() - INTERVAL '15 minutes'
ORDER BY planned_dep ASC;
"""


def build_preprocessor() -> ColumnTransformer:
    return ColumnTransformer(
        transformers=[
            (
                "cat",
                OneHotEncoder(
                    handle_unknown="ignore",
                    sparse_output=False,
                    min_frequency=5,
                ),
                CAT_COLS,
            ),
            ("num", "passthrough", NUM_COLS),
        ]
    )


def get_last_promoted_mae(conn) -> float | None:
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
        return float(row[0]) if row and row[0] is not None else None


def log_model_metrics(
    conn,
    rows_used: int,
    roc_auc: float | None,
    mae_min: float,
    bias_min: float,
    promoted: bool,
    notes: str,
) -> None:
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
                    rows_used,
                    round(roc_auc, 3) if roc_auc is not None else None,
                    round(mae_min, 2),
                    round(bias_min, 2),
                    promoted,
                    notes,
                ),
            )


def train(dry_run: bool = False) -> None:
    conn = psycopg2.connect(DATABASE_URL)
    try:
        df = pd.read_sql(FEATURE_QUERY, conn)
        print(f"Loaded {len(df):,} completed stops (rolling 60-day window).")

        if len(df) < 200:
            print("Not enough rows (< 200) to train reliably. Skipping.")
            return

        # -----------------------------------------------------------------
        # 1. Disruption Risk Classifier (all stops, including cancellations)
        # -----------------------------------------------------------------
        split_idx = int(len(df) * 0.8)
        X_clf_train = df[FEATURES].iloc[:split_idx]
        X_clf_test = df[FEATURES].iloc[split_idx:]
        y_clf_train = df["target_disrupted"].iloc[:split_idx]
        y_clf_test = df["target_disrupted"].iloc[split_idx:]

        clf_model = Pipeline(
            steps=[
                ("prep", build_preprocessor()),
                (
                    "clf",
                    HistGradientBoostingClassifier(
                        max_iter=200,
                        max_depth=6,
                        learning_rate=0.05,
                        min_samples_leaf=20,
                        l2_regularization=1.0,
                        class_weight="balanced",
                        random_state=42,
                    ),
                ),
            ]
        )
        clf_model.fit(X_clf_train, y_clf_train)

        clf_preds = clf_model.predict(X_clf_test)
        clf_probs = clf_model.predict_proba(X_clf_test)[:, 1]
        roc_auc = (
            float(roc_auc_score(y_clf_test, clf_probs))
            if len(set(y_clf_test)) > 1
            else None
        )

        print("\n--- Classifier Validation Report ---")
        print(classification_report(y_clf_test, clf_preds))
        if roc_auc is not None:
            print(f"Classifier ROC-AUC: {roc_auc:.3f}")

        # -----------------------------------------------------------------
        # 2. Delay Duration Regressor (non-cancelled stops only, L1 loss)
        # -----------------------------------------------------------------
        df_reg = df[(~df["is_cancelled"]) & (df["delay_min"].notna())].copy()
        reg_split = int(len(df_reg) * 0.8)
        X_reg_train = df_reg[FEATURES].iloc[:reg_split]
        X_reg_test = df_reg[FEATURES].iloc[reg_split:]
        y_reg_train = df_reg["delay_min"].iloc[:reg_split].to_numpy(dtype=float)
        y_reg_test = df_reg["delay_min"].iloc[reg_split:].to_numpy(dtype=float)

        reg_model = Pipeline(
            steps=[
                ("prep", build_preprocessor()),
                (
                    "reg",
                    HistGradientBoostingRegressor(
                        loss="absolute_error",
                        max_iter=250,
                        max_depth=6,
                        learning_rate=0.05,
                        min_samples_leaf=20,
                        l2_regularization=1.0,
                        random_state=42,
                    ),
                ),
            ]
        )
        reg_model.fit(X_reg_train, y_reg_train)

        y_reg_pred = np.clip(reg_model.predict(X_reg_test), 0.0, None)
        mae_min = float(mean_absolute_error(y_reg_test, y_reg_pred))
        bias_min = float(np.mean(y_reg_pred - y_reg_test))

        # Naive moving-average baseline on the exact same test rows
        naive_preds = np.clip(
            X_reg_test["rolling_1h_station_delay"].to_numpy(dtype=float), 0.0, None
        )
        naive_mae = float(mean_absolute_error(y_reg_test, naive_preds))
        naive_bias = float(np.mean(naive_preds - y_reg_test))
        mae_improvement_pct = (
            ((naive_mae - mae_min) / naive_mae) * 100 if naive_mae > 0 else 0.0
        )

        print("\n--- Delay Regressor Validation (Chronological 20% Test) ---")
        print(f"Naive 1h-Station-MA Baseline -> MAE: {naive_mae:.2f} min | Bias: {naive_bias:+.2f} min")
        print(f"{MODEL_VERSION} (L1 Loss)       -> MAE: {mae_min:.2f} min | Bias: {bias_min:+.2f} min")
        print(f"Improvement vs. Naive MA     -> {mae_improvement_pct:+.1f}% MAE reduction")

        if dry_run:
            print("\n[DRY RUN] Skipping .joblib save and ops_model_metrics insert.")
            return

        # -----------------------------------------------------------------
        # 3. Champion vs. Challenger Quality Gate
        # -----------------------------------------------------------------
        prev_mae = get_last_promoted_mae(conn)
        promoted = (prev_mae is None) or (mae_min <= prev_mae * 1.15)

        if prev_mae is None:
            notes = f"Initial promotion | Naive 1h-MA MAE: {naive_mae:.2f} min"
        elif promoted:
            notes = (
                f"Promoted vs prev MAE {prev_mae:.2f} min | "
                f"Naive 1h-MA MAE: {naive_mae:.2f} min ({mae_improvement_pct:+.1f}%)"
            )
        else:
            notes = (
                f"Rejected: MAE {mae_min:.2f} > 1.15x prev {prev_mae:.2f} min | "
                f"Naive 1h-MA MAE: {naive_mae:.2f} min"
            )

        log_model_metrics(
            conn=conn,
            rows_used=len(df),
            roc_auc=roc_auc,
            mae_min=mae_min,
            bias_min=bias_min,
            promoted=promoted,
            notes=notes,
        )

        if promoted:
            joblib.dump(clf_model, "rail_delay_model.joblib")
            joblib.dump(reg_model, "rail_delay_regressor.joblib")
            print(f"\nPromoted and saved {MODEL_VERSION} artifacts. ({notes})")
        else:
            print(f"\nQuality gate blocked promotion. ({notes})")
    finally:
        conn.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Train NRW rail delay models.")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Evaluate locally without saving .joblib files or writing to ops_model_metrics.",
    )
    args = parser.parse_args()
    train(dry_run=args.dry_run)