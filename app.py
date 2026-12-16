import os
import time
import pandas as pd
import plotly.express as px
import psycopg2
import requests
import streamlit as st
from dotenv import load_dotenv

load_dotenv()

st.set_page_config(
    page_title="NRW Rail Live Reliability & Delay Forecast Monitor",
    page_icon="🚆",
    layout="wide",
)

GITHUB_REPO = "Chenchu-906/NRW_rail_pipeline"
WORKFLOW_FILE = "ingest_rail.yaml"
COOLDOWN_SECONDS = 60


def get_secret(key: str) -> str | None:
    """Read a secret from Streamlit Cloud Secrets first, then local environment."""
    try:
        if key in st.secrets:
            return st.secrets[key]
    except Exception:
        pass
    return os.getenv(key)


def get_database_url() -> str:
    """Read DATABASE_URL from Streamlit Cloud Secrets first, then local .env."""
    db_url = get_secret("DATABASE_URL")
    if not db_url:
        st.error("DATABASE_URL not found. Add it to .env locally or Streamlit Secrets in the cloud.")
        st.stop()
    return db_url


def trigger_and_wait_for_ingestion(token: str, timeout_sec: int = 90) -> tuple[bool, str]:
    """Trigger GitHub Actions workflow_dispatch and wait until the run finishes."""
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    dispatch_url = f"https://api.github.com/repos/{GITHUB_REPO}/actions/workflows/{WORKFLOW_FILE}/dispatches"
    runs_url = f"https://api.github.com/repos/{GITHUB_REPO}/actions/workflows/{WORKFLOW_FILE}/runs?per_page=1"

    prev_id = None
    try:
        prev_resp = requests.get(runs_url, headers=headers, timeout=10)
        if prev_resp.ok and prev_resp.json().get("workflow_runs"):
            prev_id = prev_resp.json()["workflow_runs"][0]["id"]

        resp = requests.post(dispatch_url, headers=headers, json={"ref": "main"}, timeout=10)
        if resp.status_code != 204:
            return False, f"GitHub API returned HTTP {resp.status_code}. Reloading cached DB rows."

        deadline = time.time() + timeout_sec
        while time.time() < deadline:
            time.sleep(4)
            r = requests.get(runs_url, headers=headers, timeout=10)
            if not r.ok:
                continue
            runs = r.json().get("workflow_runs", [])
            if not runs:
                continue
            latest = runs[0]
            if latest["id"] != prev_id and latest["status"] == "completed":
                if latest["conclusion"] == "success":
                    return True, "Live Deutsche Bahn feed & ML forecast updated!"
                return False, f"Ingestion run finished with status: {latest['conclusion']}"

        return False, "Ingestion triggered in background—click again in ~15s to view new rows."
    except Exception as exc:
        return False, f"Could not reach GitHub Actions ({exc}). Reloading latest DB rows."


@st.cache_data(ttl=60)
def run_query(sql: str) -> pd.DataFrame:
    """Execute a read-only SQL query against Supabase with a 60-second cache."""
    conn = psycopg2.connect(get_database_url())
    try:
        return pd.read_sql(sql, conn)
    finally:
        conn.close()


# --- SQL Queries ---
LIVE_RISK_SQL = """
SELECT
    s.station_name,
    f.train_name,
    COALESCE(p.destination, f.destination, 'Unknown') AS destination,
    f.planned_dep,
    f.actual_dep,
    f.delay_min,
    f.is_cancelled,
    f.planned_platform,
    f.actual_platform,
    p.predicted_delay_min,
    ROUND(p.delay_risk_prob * 100, 1) AS risk_pct,
    p.risk_level,
    p.scored_at
FROM pred_train_risks p
JOIN fact_train_stops f ON p.stop_id = f.stop_id
JOIN dim_stations s ON f.eva_no = s.eva_no
WHERE f.planned_dep >= (NOW() AT TIME ZONE 'Europe/Berlin') - INTERVAL '15 minutes'
ORDER BY f.planned_dep ASC
LIMIT 200;
"""

FALLBACK_RISK_SQL = """
SELECT
    s.station_name,
    f.train_name,
    COALESCE(p.destination, f.destination, 'Unknown') AS destination,
    f.planned_dep,
    f.actual_dep,
    f.delay_min,
    f.is_cancelled,
    f.planned_platform,
    f.actual_platform,
    p.predicted_delay_min,
    ROUND(p.delay_risk_prob * 100, 1) AS risk_pct,
    p.risk_level,
    p.scored_at
FROM pred_train_risks p
JOIN fact_train_stops f ON p.stop_id = f.stop_id
JOIN dim_stations s ON f.eva_no = s.eva_no
ORDER BY f.planned_dep DESC
LIMIT 200;
"""

CORRIDOR_KPI_SQL = """
SELECT
    s.station_name,
    s.corridor_role,
    s.latitude,
    s.longitude,
    f.train_name,
    EXTRACT(HOUR FROM f.planned_dep)::INT AS hour_of_day,
    f.delay_min,
    f.is_cancelled,
    CASE WHEN f.planned_platform IS DISTINCT FROM f.actual_platform THEN 1 ELSE 0 END AS platform_changed
FROM fact_train_stops f
JOIN dim_stations s ON f.eva_no = s.eva_no;
"""

PIPELINE_SLA_SQL = """
SELECT
    DATE_TRUNC('hour', run_timestamp) AS run_hour,
    endpoint,
    http_status,
    latency_ms,
    records_upserted
FROM ops_pipeline_logs
ORDER BY run_timestamp DESC
LIMIT 500;
"""

MODEL_METRICS_SQL = """
SELECT
    run_id,
    trained_at,
    model_version,
    rows_used,
    roc_auc,
    mae_min,
    bias_min,
    promoted,
    notes
FROM ops_model_metrics
ORDER BY trained_at ASC;
"""

FORECAST_AUDIT_SQL = """
SELECT
    station_name,
    train_name,
    planned_dep,
    risk_level,
    predicted_delay_min,
    actual_delay_min,
    is_cancelled,
    forecast_error_min,
    abs_error_min
FROM vw_prediction_accuracy
ORDER BY planned_dep DESC
LIMIT 300;
"""

# --- Header & Sidebar ---
st.title("🚆 NRW Rail Reliability & ML Delay Forecast Monitor")
st.caption(
    "Deutsche Bahn Live API → GitHub Actions (20-min ETL + Daily Continuous Retraining) "
    "→ Supabase PostgreSQL → Dual HistGradientBoosting (Risk Classifier + L1 Delay Regressor)"
)

if "last_manual_trigger" not in st.session_state:
    st.session_state.last_manual_trigger = 0.0

with st.sidebar:
    st.header("Controls")
    if st.button("🔄 Refresh Live Data", use_container_width=True):
        gh_token = get_secret("GITHUB_TOKEN")
        elapsed = time.time() - st.session_state.last_manual_trigger

        if gh_token and elapsed >= COOLDOWN_SECONDS:
            st.session_state.last_manual_trigger = time.time()
            with st.spinner("Fetching live Deutsche Bahn data & scoring delays (~40s)..."):
                ok, msg = trigger_and_wait_for_ingestion(gh_token)
            if ok:
                st.success(msg)
            else:
                st.info(msg)
        elif gh_token and elapsed < COOLDOWN_SECONDS:
            remaining = int(COOLDOWN_SECONDS - elapsed)
            st.info(f"Recently refreshed—reloading latest DB rows (cooldown {remaining}s).")

        st.cache_data.clear()
        st.rerun()

    st.markdown("---")
    st.markdown(
        "**Punctuality Definitions**\n"
        "- **Official DB:** `< 6 min` delay, *excluding* cancellations\n"
        "- **True Commuter:** `< 6 min` delay out of *all* scheduled trains"
    )

# Load datasets
try:
    df_live = run_query(LIVE_RISK_SQL)
    showing_fallback = False
    if df_live.empty:
        df_live = run_query(FALLBACK_RISK_SQL)
        showing_fallback = True

    df_kpi = run_query(CORRIDOR_KPI_SQL)
    df_sla = run_query(PIPELINE_SLA_SQL)
    df_metrics = run_query(MODEL_METRICS_SQL)
    df_audit = run_query(FORECAST_AUDIT_SQL)
except Exception as exc:
    st.error(f"Database query failed: {exc}")
    st.stop()

# Shared station filter
stations = ["All Stations"] + sorted(df_kpi["station_name"].dropna().unique().tolist())
selected_station = st.sidebar.selectbox("Filter Station", stations)

if selected_station != "All Stations":
    df_live_view = df_live[df_live["station_name"] == selected_station].copy()
    df_kpi_view = df_kpi[df_kpi["station_name"] == selected_station].copy()
    df_audit_view = df_audit[df_audit["station_name"] == selected_station].copy()
else:
    df_live_view = df_live.copy()
    df_kpi_view = df_kpi.copy()
    df_audit_view = df_audit.copy()

tab1, tab2, tab3, tab4 = st.tabs([
    "🔮 Live ML Forecast Board",
    "📊 Corridor KPIs & Bottlenecks",
    "🤖 MLOps & Forecast Audit",
    "⚙️ Pipeline Health & SLA",
])

# =====================================================================
# TAB 1: LIVE DEPARTURE & DUAL ML FORECAST BOARD
# =====================================================================
with tab1:
    st.subheader("Upcoming Departures: Predicted Delay (min) & Disruption Risk (≥ 6 min or Cancelled)")

    if not df_live_view.empty and "scored_at" in df_live_view.columns:
        latest_ts = pd.to_datetime(df_live_view["scored_at"]).max()
        status_note = f"Last live ingestion & ML forecast: **{latest_ts.strftime('%d %b %Y, %H:%M')} CET**"
        if showing_fallback:
            status_note += " *(showing most recently scored departures while waiting for next scheduled window)*"
        st.caption(status_note)

    if df_live_view.empty:
        st.info("No departure forecast rows found yet. Click 'Refresh Live Data' in the sidebar to run ingestion.")
    else:
        df_live_view["is_cancelled"] = df_live_view["is_cancelled"].fillna(False).astype(bool)
        df_live_view["display_risk_level"] = df_live_view["risk_level"].where(
            ~df_live_view["is_cancelled"], "CANCELLED"
        )
        df_live_view["live_status"] = df_live_view.apply(
            lambda r: "CANCELLED"
            if r["is_cancelled"]
            else f"{0 if pd.isna(r['delay_min']) else int(r['delay_min'])} min",
            axis=1,
        )
        df_live_view["display_est_delay"] = df_live_view["predicted_delay_min"].mask(
            df_live_view["is_cancelled"], float("nan")
        )

        risk_options = ["CANCELLED", "HIGH", "MEDIUM", "LOW"]
        selected_risks = st.multiselect(
            "Filter by Status / ML Risk Tier",
            options=risk_options,
            default=risk_options,
        )
        filtered_live = df_live_view[df_live_view["display_risk_level"].isin(selected_risks)].copy()

        if filtered_live.empty:
            st.info("No departures match the selected status or risk tiers.")
        else:
            running_live = filtered_live[~filtered_live["is_cancelled"]]
            avg_est_delay = running_live["display_est_delay"].dropna().mean()
            est_delay_label = f"{avg_est_delay:.1f} min" if pd.notna(avg_est_delay) else "—"
            avg_live_delay = running_live["delay_min"].dropna().mean()
            live_delay_label = f"{avg_live_delay:.1f} min" if pd.notna(avg_live_delay) else "—"

            c1, c2, c3, c4, c5 = st.columns(5)
            c1.metric("Upcoming Departures", f"{len(filtered_live):,}")
            c2.metric(
                "High-Risk / Cancelled",
                int(filtered_live["display_risk_level"].isin(["HIGH", "CANCELLED"]).sum()),
            )
            c3.metric("Avg Risk Probability", f"{filtered_live['risk_pct'].mean():.1f}%")
            c4.metric("Avg Predicted Delay", est_delay_label)
            c5.metric("Live Avg Delay (Running)", live_delay_label)

            def highlight_risk(val: str) -> str:
                if val == "CANCELLED":
                    return "background-color: #b91c1c55; color: #ff6b6b; font-weight: bold;"
                if val == "HIGH":
                    return "background-color: #ff4b4b33; color: #ff4b4b; font-weight: bold;"
                if val == "MEDIUM":
                    return "background-color: #ffa50033; color: #ffa500; font-weight: bold;"
                return "background-color: #00cc9633; color: #00cc96; font-weight: bold;"

            def highlight_status(val: str) -> str:
                if val == "CANCELLED":
                    return "background-color: #b91c1c55; color: #ff6b6b; font-weight: bold;"
                return ""

            display_cols = [
                "station_name",
                "train_name",
                "destination",
                "planned_dep",
                "live_status",
                "display_est_delay",
                "risk_pct",
                "display_risk_level",
                "planned_platform",
                "actual_platform",
            ]
            styled = (
                filtered_live[display_cols]
                .rename(columns={
                    "station_name": "Station",
                    "train_name": "Train",
                    "destination": "Destination",
                    "planned_dep": "Planned Dep.",
                    "live_status": "Live Status",
                    "display_est_delay": "Est. Delay (min)",
                    "risk_pct": "ML Risk (%)",
                    "display_risk_level": "Risk Tier",
                    "planned_platform": "Plan Plat.",
                    "actual_platform": "Actual Plat.",
                })
                .style.map(highlight_risk, subset=["Risk Tier"])
                .map(highlight_status, subset=["Live Status"])
                .format(
                    {"ML Risk (%)": "{:.1f}%", "Est. Delay (min)": "{:.1f}"},
                    na_rep="—",
                )
            )
            st.dataframe(styled, use_container_width=True, hide_index=True)

# =====================================================================
# TAB 2: NRW CORRIDOR KPIs & BOTTLENECKS
# =====================================================================
with tab2:
    st.subheader("Official DB Punctuality vs. True Commuter Reliability")

    if df_kpi_view.empty:
        st.info("No historical stop data available yet.")
    else:
        total_trains = len(df_kpi_view)
        non_cancelled = df_kpi_view[~df_kpi_view["is_cancelled"]]
        on_time = non_cancelled[non_cancelled["delay_min"] < 6]

        official_pct = (len(on_time) / len(non_cancelled) * 100) if len(non_cancelled) else 0.0
        true_pct = (len(on_time) / total_trains * 100) if total_trains else 0.0
        gap_pct = true_pct - official_pct
        cancelled_cnt = int(df_kpi_view["is_cancelled"].sum())
        plat_changes = int(df_kpi_view["platform_changed"].sum())

        k1, k2, k3, k4, k5 = st.columns(5)
        k1.metric("Total Tracked Stops", f"{total_trains:,}")
        k2.metric("Official DB Punctuality", f"{official_pct:.1f}%")
        k3.metric("True Commuter Reliability", f"{true_pct:.1f}%", delta=f"{gap_pct:.1f}% vs DB")
        k4.metric("Cancellations", f"{cancelled_cnt:,}")
        k5.metric("Platform Changes", f"{plat_changes:,}")

        col_left, col_right = st.columns(2)

        with col_left:
            hourly = (
                non_cancelled.groupby("hour_of_day", as_index=False)["delay_min"]
                .mean()
                .sort_values("hour_of_day")
            )
            fig_hour = px.line(
                hourly,
                x="hour_of_day",
                y="delay_min",
                markers=True,
                title="Average Delay by Hour of Day (Commuter Rush Curve)",
                labels={"hour_of_day": "Hour of Day (CET)", "delay_min": "Avg Delay (min)"},
            )
            fig_hour.update_layout(xaxis=dict(dtick=2))
            st.plotly_chart(fig_hour, use_container_width=True)

        with col_right:
            worst_lines = (
                df_kpi_view.groupby("train_name", as_index=False)
                .agg(
                    avg_delay=("delay_min", "mean"),
                    trips=("train_name", "count"),
                    cancellations=("is_cancelled", "sum"),
                )
            )
            worst_lines = worst_lines[worst_lines["trips"] >= 3].nlargest(10, "avg_delay")
            fig_lines = px.bar(
                worst_lines.sort_values("avg_delay"),
                x="avg_delay",
                y="train_name",
                orientation="h",
                color="avg_delay",
                color_continuous_scale="Reds",
                title="Top 10 Most Delayed Train Lines (min 3 trips)",
                labels={"avg_delay": "Avg Delay (min)", "train_name": "Train Line"},
                hover_data=["trips", "cancellations"],
            )
            st.plotly_chart(fig_lines, use_container_width=True)

        station_geo = (
            df_kpi.groupby(["station_name", "corridor_role", "latitude", "longitude"], as_index=False)
            .agg(
                avg_delay=("delay_min", "mean"),
                total_stops=("train_name", "count"),
                cancellations=("is_cancelled", "sum"),
            )
        )
        station_geo["marker_size"] = station_geo["avg_delay"].clip(lower=1)
        fig_map = px.scatter_map(
            station_geo,
            lat="latitude",
            lon="longitude",
            size="marker_size",
            color="avg_delay",
            hover_name="station_name",
            hover_data=["corridor_role", "total_stops", "cancellations"],
            color_continuous_scale="OrRd",
            zoom=8.5,
            height=380,
            title="NRW Corridor Station Delay Severity Map",
        )
        fig_map.update_layout(map_style="carto-positron", margin=dict(l=0, r=0, t=40, b=0))
        st.plotly_chart(fig_map, use_container_width=True)

# =====================================================================
# TAB 3: CONTINUOUS TRAINING REGISTRY & LIVE FORECAST AUDIT
# =====================================================================
with tab3:
    st.subheader("Continuous Training Model Registry (`ops_model_metrics`)")

    if df_metrics.empty:
        st.info("No retraining runs logged in ops_model_metrics yet.")
    else:
        latest = df_metrics.iloc[-1]
        m1, m2, m3, m4, m5 = st.columns(5)
        m1.metric("Active Version", str(latest["model_version"]))
        m2.metric("Training Rows (60d)", f"{int(latest['rows_used']):,}")
        m3.metric("Classifier ROC-AUC", f"{float(latest['roc_auc']):.3f}" if pd.notna(latest["roc_auc"]) else "—")
        m4.metric("Regressor Val MAE", f"{float(latest['mae_min']):.2f} min")
        m5.metric("Regressor Val Bias", f"{float(latest['bias_min']):+.2f} min")

        col_m1, col_m2 = st.columns(2)
        with col_m1:
            fig_mae = px.line(
                df_metrics,
                x="trained_at",
                y="mae_min",
                markers=True,
                title="Delay Regressor Validation MAE Over Retraining Runs",
                labels={"trained_at": "Retrain Timestamp (UTC)", "mae_min": "MAE (min)"},
            )
            st.plotly_chart(fig_mae, use_container_width=True)

        with col_m2:
            fig_auc = px.line(
                df_metrics,
                x="trained_at",
                y="roc_auc",
                markers=True,
                title="Disruption Classifier ROC-AUC Over Retraining Runs",
                labels={"trained_at": "Retrain Timestamp (UTC)", "roc_auc": "ROC-AUC"},
            )
            st.plotly_chart(fig_auc, use_container_width=True)

        with st.expander("View Full Retraining & Quality Gate Log"):
            st.dataframe(
                df_metrics.sort_values("trained_at", ascending=False),
                use_container_width=True,
                hide_index=True,
            )

    st.markdown("---")
    st.subheader("Closed-Loop Live Accuracy: Predicted vs. Actual Delay (`vw_prediction_accuracy`)")

    audit_running = df_audit_view[~df_audit_view["is_cancelled"]].copy() if not df_audit_view.empty else df_audit_view
    if audit_running.empty:
        st.info("Waiting for newly scored trains to finish departing so realized accuracy can be audited.")
    else:
        live_mae = audit_running["abs_error_min"].mean()
        live_bias = audit_running["forecast_error_min"].mean()

        a1, a2, a3 = st.columns(3)
        a1.metric("Audited Departures", f"{len(audit_running):,}")
        a2.metric("Realized Live MAE", f"{live_mae:.2f} min")
        a3.metric("Realized Live Bias", f"{live_bias:+.2f} min")

        max_val = float(
            max(audit_running["actual_delay_min"].max(), audit_running["predicted_delay_min"].max(), 10)
        )
        fig_scatter = px.scatter(
            audit_running,
            x="actual_delay_min",
            y="predicted_delay_min",
            color="risk_level",
            color_discrete_map={"HIGH": "#ff4b4b", "MEDIUM": "#ffa500", "LOW": "#00cc96"},
            hover_data=["station_name", "train_name", "planned_dep", "forecast_error_min"],
            title="Predicted vs. Realized Delay (Dashed Line = Perfect Forecast)",
            labels={
                "actual_delay_min": "Actual Delay (min)",
                "predicted_delay_min": "Predicted Delay (min)",
            },
        )
        fig_scatter.add_shape(
            type="line",
            x0=0,
            y0=0,
            x1=max_val,
            y1=max_val,
            line=dict(color="gray", dash="dash"),
        )
        st.plotly_chart(fig_scatter, use_container_width=True)

# =====================================================================
# TAB 4: PIPELINE HEALTH & SLA MONITOR
# =====================================================================
with tab4:
    st.subheader("Automated ETL & DB API Observability (`ops_pipeline_logs`)")

    if df_sla.empty:
        st.info("No pipeline run logs found yet.")
    else:
        uptime_pct = (df_sla["http_status"] == 200).mean() * 100
        avg_latency = df_sla["latency_ms"].mean()
        total_upserted = int(df_sla["records_upserted"].sum())

        s1, s2, s3 = st.columns(3)
        s1.metric("DB API Uptime", f"{uptime_pct:.1f}%")
        s2.metric("Avg API Latency", f"{avg_latency:.0f} ms")
        s3.metric("Recent Records Upserted", f"{total_upserted:,}")

        hourly_sla = (
            df_sla.groupby("run_hour", as_index=False)
            .agg(avg_latency_ms=("latency_ms", "mean"), records=("records_upserted", "sum"))
            .sort_values("run_hour")
        )
        fig_sla_chart = px.line(
            hourly_sla,
            x="run_hour",
            y="avg_latency_ms",
            markers=True,
            title="Hourly Deutsche Bahn API Response Latency (ms)",
            labels={"run_hour": "Timestamp (UTC)", "avg_latency_ms": "Avg Latency (ms)"},
        )
        st.plotly_chart(fig_sla_chart, use_container_width=True)