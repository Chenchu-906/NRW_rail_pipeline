# NRW Rail Delay Tracker & Forecast

Live dashboard: **https://nrw-rail-monitor.streamlit.app/**

I commute around NRW and got tired of Deutsche Bahn's official punctuality numbers not matching what actually happens on the platform. DB counts a train as "on time" if it is under 6 minutes late, and cancelled trains are left out of that calculation altogether.

I built this project to track regional and long-distance stops across NRW stations automatically, measure true commuter reliability (including cancellations), and predict both disruption risk and expected delay duration for upcoming departures.

## How it works

1. **Ingestion (`Ingestion.py`)**: Runs every 15 minutes via GitHub Actions. It pulls the static hourly schedule from DB's `/plan` XML endpoint, joins it with live changes from `/fchg`, calculates actual delays and platform changes, and upserts everything into Supabase PostgreSQL using `stop_id` as the conflict key so re-runs don't create duplicates. API latency and HTTP status codes are logged to `ops_pipeline_logs`.
2. **Scoring (`predict_delay.py`)**: Runs right after ingestion. It pulls upcoming departures, computes live 1-hour station, line, and corridor-wide congestion features directly in SQL, and writes two predictions per stop to `pred_train_risks`:
   - Probability of a severe disruption (`>= 6 min` delay or cancellation), bucketed into `LOW`, `MEDIUM`, and `HIGH`.
   - Estimated delay in minutes.
3. **Daily Retraining (`train_model.py` + `retrain_model.yml`)**: Runs once a day at 03:00 UTC on a rolling 60-day window of completed stops. Before overwriting the saved `.joblib` files, it evaluates the new model against a 1-hour rolling moving-average baseline and checks validation MAE against the last promoted run in `ops_model_metrics`. If it passes the quality gate, the workflow commits the refreshed models back to `main`.
4. **Dashboard (`app.py`)**: A 4-tab Streamlit app connected directly to Supabase:
   - Live forecast board (upcoming departures, destination, live delay, predicted delay, risk tier)
   - Corridor KPIs (official DB punctuality vs. true commuter reliability, rush-hour curve, worst lines, station map)
   - Model registry & live forecast audit (`ops_model_metrics` + `vw_prediction_accuracy`, comparing predictions against what actually happened after trains departed)
   - Pipeline SLA monitor (DB API uptime, latency, upserted row counts)

## Database layout (Supabase / PostgreSQL)

- `dim_stations`: station EVA numbers, names, corridor roles, coordinates
- `fact_train_stops`: planned/actual departure times, platforms, delay in minutes, cancellation flag, destination
- `pred_train_risks`: live model outputs (`delay_risk_prob`, `risk_level`, `predicted_delay_min`)
- `ops_pipeline_logs`: ingestion run timestamps, HTTP status, latency, row counts
- `ops_model_metrics`: retraining history (rows used, ROC-AUC, MAE, bias, promotion flag, benchmark notes)
- `vw_prediction_accuracy`: view joining `pred_train_risks` back to `fact_train_stops` once departures finish

## Modeling & iteration results

The pipeline trains two separate `scikit-learn` models on 12 features: station (`eva_no`), train category, train name, hour of day, day of week, weekend flag, platform change flag, plus five rolling 1-hour live features computed in PostgreSQL (`rolling_1h_station_delay`, `rolling_1h_line_delay`, `rolling_1h_cancel_rate`, `network_1h_delay`, and `trains_last_1h`).

- **Disruption Classifier (`HistGradientBoostingClassifier`)**: trained on all completed stops (including cancellations) with balanced class weights.
- **Delay Regressor (`HistGradientBoostingRegressor`, `loss="absolute_error"`)**: trained only on non-cancelled stops, since cancelled trains have no delay duration.

Train/test splits are strictly chronological (`80/20`, ordered by `planned_dep`) to avoid leaking future congestion into training.

| Model / Benchmark | Rows | Classifier ROC-AUC | Delay MAE | Delay Bias |
| :--- | :---: | :---: | :---: | :---: |
| Naive 1h Station Moving Average | 6,038 | — | 7.69 min | -0.60 min |
| `rf_dual_v1` (Random Forest, 7 features, L2) | 5,756 | 0.734 | 7.32 min | -0.09 min |
| **`hgb_dual_v2` (HistGB, 12 features, L1)** | **6,038** | **0.755** | **5.88 min** | **-3.24 min** |

Two things drove the drop from `7.32 min` to `5.88 min` MAE (a **23.5% reduction** over the 1-hour moving-average baseline):
- Adding live line-level delay, station cancellation rate, and corridor-wide spillover gave the model real operational context instead of looking at each station in isolation.
- Switching from squared-error Random Forest to L1-loss gradient boosting stopped rare 60+ minute breakdowns from pulling normal forecasts upward. Because rail delays are heavily right-skewed, optimizing for L1 targets the median rather than the mean, which explains why average bias moved to `-3.24 min` while everyday MAE improved substantially.

### Known limitations & what I want to work on next

- **External context**: Weather (heavy rain, wind, ice) and school/public holidays aren't in the feature set yet. Pulling hourly DWD / Open-Meteo weather data per station is the next planned upgrade.
- **Upstream propagation**: `rolling_1h_line_delay` averages a line across all tracked stations, but doesn't yet explicitly trace the exact upstream stop order for a specific train run.
- **Engineering polish**: Right now `.joblib` artifacts are committed back to Git by the daily workflow, and there is no `pytest` suite running in CI yet. Moving model storage to object storage (e.g. Supabase Storage) and adding automated schema/feature tests are next on the list.

## Running locally

Requirements: Python 3.11+, a Supabase PostgreSQL database, and API credentials from the Deutsche Bahn API Marketplace (Timetables API).

1. Clone the repo and install dependencies:
   ```bash
   git clone [https://github.com/Chenchu-906/NRW_rail_pipeline.git](https://github.com/Chenchu-906/NRW_rail_pipeline.git)
   cd NRW_rail_pipeline
   pip install -r requirements.txt
   
![img.png](img.png) 


![img_1.png](img_1.png)