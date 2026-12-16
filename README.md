# 🚆 NRW Rail Reliability & Delay Forecast Monitor

An end-to-end, zero-cost data engineering and MLOps pipeline that ingests live Deutsche Bahn timetable feeds across North Rhine-Westphalia (NRW), stores structured operational telemetry in PostgreSQL, forecasts train delays and disruption risk using dual Gradient Boosting models, and serves an interactive Streamlit monitoring dashboard.

🔗 **Live Dashboard:** [NRW Rail Monitor](https://lnkd.in/eQ7nhthq)  
📦 **Repository:** [Chenchu-906/NRW_rail_pipeline](https://github.com/Chenchu-906/NRW_rail_pipeline)

---

## 🏗️ System Architecture

```text
Deutsche Bahn Timetables API (XML)
        │
        ▼  (Triggered every 30 min via cron-job.org + on-demand UI button)
GitHub Actions Runner (Python ETL + ML Inference)
        │
        ├──► Ingestion.py      ──► Upserts live stops & platform changes into Supabase PostgreSQL
        ├──► predict_delay.py  ──► Scores upcoming departures (Risk Tier + Predicted Delay)
        └──► train_model.py    ──► Daily 10:00 CET rolling 60-day retraining & quality gate
        │
        ▼
Supabase PostgreSQL (Star Schema + Closed-Loop Audit Views)
        │
        ▼
Streamlit Community Cloud Dashboard (4-Tab Live Forecast, KPI, MLOps & SLA Monitor)
```

---

## ✨ Key Features

- **20-Minute Automated ETL + On-Demand Live Refresh:** External `cron-job.org` scheduling calls GitHub's `workflow_dispatch` API reliably every 30 minutes (`Europe/Berlin`), paired with a cooldown-protected **Refresh Live Data** button in the Streamlit sidebar that dispatches an on-demand ingestion run and refreshes the UI once complete.
- **Dual-Target Machine Learning Pipeline:**
  - **Disruption Risk Classifier (`HistGradientBoostingClassifier`):** Predicts the probability of severe disruption (`>= 6 min` delay or cancellation), assigning `HIGH`, `MEDIUM`, `LOW`, or `CANCELLED` status badges.
  - **Delay Duration Regressor (`HistGradientBoostingRegressor` with L1 loss):** Forecasts expected delay in minutes for active trains.
- **Official DB Punctuality vs. True Commuter Reliability:** Quantifies the gap between Deutsche Bahn's official punctuality metric (`< 6 min` delay, *excluding* cancellations) and true commuter reliability (`< 6 min` out of *all* scheduled trains) across major NRW hubs (Hagen, Dortmund, Wuppertal, Düsseldorf, Münster, and surrounding corridor nodes).
- **Daily Continuous Training & Closed-Loop Audit:** Automated retraining runs daily at `10:00` CET on a rolling 60-day window (`ops_model_metrics`), while `vw_prediction_accuracy` compares past forecasts against actual arrival/departure delays once trains complete their trips.
- **Pipeline SLA & API Observability:** Tracks Deutsche Bahn API uptime, response latency (ms), and upserted record counts in `ops_pipeline_logs`.

---

## 🗄️ Database Schema (Supabase PostgreSQL)

| Object | Type | Purpose |
| :--- | :--- | :--- |
| `dim_stations` | Dimension Table | Monitored NRW stations, EVA numbers, corridor roles, and coordinates |
| `fact_train_stops` | Fact Table | Idempotent upserts of planned vs. actual departures, delays, cancellations, and platform changes |
| `pred_train_risks` | Prediction Table | Live model outputs (`predicted_delay_min`, `delay_risk_prob`, `risk_level`, `scored_at`) |
| `ops_model_metrics` | MLOps Registry | Retraining run history, row counts, validation `ROC-AUC`, `MAE`, `Bias`, and promotion status |
| `ops_pipeline_logs` | Observability Log | API HTTP status codes, request latency, and upserted row telemetry |
| `vw_prediction_accuracy` | Analytical View | Closed-loop join comparing forecasted delays against realized train delays |

---

## 🛠️ Tech Stack

- **Language & Data Processing:** Python 3.11, `pandas`, `numpy`, `xml.etree.ElementTree`, `requests`
- **Machine Learning:** `scikit-learn` (`HistGradientBoostingClassifier`, `HistGradientBoostingRegressor`), `joblib`
- **Database:** PostgreSQL (Supabase) via `psycopg2`
- **Orchestration & Scheduling:** GitHub Actions (`workflow_dispatch`) + `cron-job.org`
- **Frontend & Visualization:** Streamlit Community Cloud, Plotly Express

---

## ⚙️ Local Setup & Configuration

1. **Clone the repository and install dependencies:**
   ```bash
   git clone [https://github.com/Chenchu-906/NRW_rail_pipeline.git](https://github.com/Chenchu-906/NRW_rail_pipeline.git)
   cd NRW_rail_pipeline
   pip install -r requirements.txt
   ```

2. **Configure environment variables:**
   Create a `.env` file in the project root (never commit `.env` to Git):
   ```env
   DB_CLIENT_ID=your_deutsche_bahn_client_id
   DB_API_KEY=your_deutsche_bahn_api_key
   DATABASE_URL=postgresql://postgres.<project_ref>:<password>@[aws-0-eu-central-1.pooler.supabase.com:6543/postgres](https://aws-0-eu-central-1.pooler.supabase.com:6543/postgres)
   GITHUB_TOKEN=github_pat_optional_for_on_demand_ui_refresh
   ```

3. **Run the Streamlit dashboard locally:**
   ```bash
   streamlit run app.py
   ```

---

## 🚀 Roadmap

- [ ] Integrate hourly weather covariates (precipitation, wind speed, temperature) via Open-Meteo API
- [ ] Add upstream corridor delay propagation features across connected NRW junctions
- [ ] Configure automated 90-day raw stop archival to stay within Supabase free-tier storage limits