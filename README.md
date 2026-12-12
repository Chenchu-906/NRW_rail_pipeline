# NRW Rail Delay Tracker & Forecast

Live dashboard: https://nrw-rail-monitor.streamlit.app/

I commute around NRW and got tired of Deutsche Bahn's official punctuality numbers not matching what actually happens on the platform. DB counts a train as "on time" if it is under 6 minutes late, and cancelled trains are left out of that calculation altogether.

I built this project to track regional and long-distance stops across NRW stations automatically, measure true commuter reliability (including cancellations), and predict both disruption risk and expected delay duration for upcoming departures.

## How it works

1. **Ingestion (`Ingestion.py`)**: Runs every 15 minutes via GitHub Actions. It pulls the static hourly schedule from DB's `/plan` XML endpoint, joins it with live updates from `/fchg`, calculates actual delays and platform changes, and upserts everything into Supabase PostgreSQL using `stop_id` as the conflict key so re-runs don't create duplicates. API latency and HTTP status codes are logged to `ops_pipeline_logs`.
2. **Scoring (`predict_delay.py`)**: Runs right after ingestion. It pulls departures scheduled from 15 minutes ago onward, computes the rolling 1-hour average delay at each station, and writes two predictions per stop to `pred_train_risks`:
   - Probability of a severe disruption (`>= 6 min` delay or cancellation), bucketed into `LOW`, `MEDIUM`, and `HIGH`.
   - Estimated delay in minutes.
3. **Daily Retraining (`train_model.py` + `retrain_model.yml`)**: Runs once a day at 03:00 UTC on a rolling 60-day window of completed stops. Before overwriting the saved `.joblib` files, it checks the new validation MAE against the last promoted run in `ops_model_metrics`. If the error doesn't blow up past the threshold, the workflow commits the refreshed models back to `main`.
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
- `ops_model_metrics`: retraining history (rows used, ROC-AUC, MAE, bias, promotion flag)
- `vw_prediction_accuracy`: view joining `pred_train_risks` back to `fact_train_stops` once departures finish

## Modeling notes & current baseline

The pipeline trains two separate `scikit-learn` Random Forest models (`rf_dual_v1`) on 7 features: station (`eva_no`), train category, train name, hour of day, day of week, platform change flag, and rolling 1-hour station delay.

- **Classifier (`RandomForestClassifier`)**: trained on all completed stops (including cancellations) with balanced class weights.
- **Regressor (`RandomForestRegressor`)**: trained only on non-cancelled stops, since cancelled trains have no delay duration.

Train/test splits are strictly chronological (80/20) to avoid leaking future congestion into training.

Baseline logged on the first 5,756 completed stops:
- **Classifier ROC-AUC**: `0.734`
- **Regressor MAE**: `7.32 min`
- **Regressor Bias**: `-0.09 min`

### Known limitations & what I want to improve next

- **Skewed delays hurt MAE**: Most trains are 0 to 4 minutes late, while occasional 60+ minute disruptions pull Random Forest's squared-error splits upward. I kept Random Forest as a baseline while the database builds history; once there are a few weeks of data, I plan to switch to LightGBM with L1 (MAE) or Huber loss.
- **Missing context**: Right now the only live congestion feature is the 1-hour station average. Adding line-specific live delay (e.g. whether `RE 13` is already running late upstream) and hourly weather data should help cut the delay error down.

## Running locally

Requirements: Python 3.11+, a Supabase PostgreSQL database, and API credentials from the Deutsche Bahn API Marketplace (Timetables API).

1. Clone the repo and install dependencies:
   ```bash
   git clone [https://github.com/Chenchu-906/NRW_rail_pipeline.git](https://github.com/Chenchu-906/NRW_rail_pipeline.git)
   cd NRW_rail_pipeline
   pip install -r requirements.txt
   
![img.png](img.png) 


![img_1.png](img_1.png)