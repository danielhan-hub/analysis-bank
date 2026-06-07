"""Generated from analyses/q1_for_submission/chart.ipynb on promotion.

Renders the "LTS per-user sales lift" two-bar comparison for
SANDBOX_DB.DANIELHAN.a_20260601_a647a8: average per-user sales in the
initial post-acquisition window vs. over the full LTS window for an
ad-attributed NTB cohort, with the lift ratio annotated between the bars.

Data is loaded by CALLing the stored procedure directly via
iq.get_conn + cur.description (NOT iq.query — CALL results break
fetch_pandas_all on current snowflake-connector-python, and DictCursor
loses column names). Never reads a CSV.
"""
from pathlib import Path

import instaquery as iq
import matplotlib.pyplot as plt
import matplotlib.colors as mcolors
import matplotlib.dates as mdates
import numpy as np
import pandas as pd
from matplotlib.patches import Rectangle
from matplotlib.ticker import FuncFormatter

# --- Brand colors (Instacart palette — single source of truth) ---
KALE         = "#003d29"
CASHEW       = "#faf1e5"
LIGHT_CASHEW = "#fffbf7"
LIME         = "#0aad0a"
POMEGRANATE  = "#ba0239"
CINNAMON     = "#c22f00"
PLUS_PLUM    = "#750046"
CARROT       = "#ff7009"
GUAVA        = "#ff7a98"
TURMERIC     = "#ecaa01"
PLUS_BERRY   = "#b9017a"

mcolors.get_named_colors_mapping().update({
    "kale": KALE, "cashew": CASHEW, "light_cashew": LIGHT_CASHEW,
    "lime": LIME, "pomegranate": POMEGRANATE, "cinnamon": CINNAMON,
    "plus_plum": PLUS_PLUM, "carrot": CARROT, "guava": GUAVA,
    "turmeric": TURMERIC, "plus_berry": PLUS_BERRY,
})

TYPOGRAPHY_ON = {
    KALE: CASHEW, POMEGRANATE: CASHEW, CINNAMON: CASHEW, PLUS_PLUM: CASHEW,
    CARROT: CASHEW, PLUS_BERRY: CASHEW, LIME: KALE, GUAVA: KALE,
    TURMERIC: KALE, CASHEW: KALE, LIGHT_CASHEW: KALE,
}

IC_DARKGREEN = KALE
IC_GREEN     = LIME
IC_BLACK     = KALE
IC_BG        = LIGHT_CASHEW
IC_GRID      = KALE

ACCENT_ORANGE  = CARROT
COLOR_NEGATIVE = POMEGRANATE

SERIES_COLORS = [KALE, CARROT, POMEGRANATE, PLUS_BERRY,
                 TURMERIC, CINNAMON, PLUS_PLUM, GUAVA]

PHASE_TINT_1 = KALE
PHASE_TINT_2 = CARROT

TITLE_SIZE = 14
AXIS_TITLE = 12
TICK_LABEL = 10
DATA_LABEL = 11
ANNOTATION = 11

FIGSIZE_DEFAULT = (8, 5)
FIGSIZE_WIDE    = (10, 5)
DPI = 150

plt.rcParams["font.family"] = "sans-serif"
plt.rcParams["font.sans-serif"] = ["Instacart Sans", "Arial", "Helvetica Neue", "DejaVu Sans"]


def apply_ic_style(ax, fig=None, *, grid_axis=None, transparent=True):
    if fig is not None:
        if transparent:
            fig.patch.set_alpha(0)
        else:
            fig.patch.set_facecolor(IC_BG)
    if transparent:
        ax.set_facecolor("none")
    else:
        ax.set_facecolor(IC_BG)
    ax.set_axisbelow(True)
    if grid_axis is None:
        ax.grid(False)
    else:
        ax.grid(True, axis=grid_axis, alpha=0.15, linestyle="-",
                color=IC_GRID, linewidth=0.8)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    for spine in (ax.spines["left"], ax.spines["bottom"]):
        spine.set_color(IC_BLACK)
        spine.set_linewidth(1.0)
    ax.tick_params(axis="both", colors=IC_BLACK, labelsize=TICK_LABEL)


def pad_ylim_for_labels(ax, headroom_frac=0.12):
    ymin, ymax = ax.get_ylim()
    ax.set_ylim(ymin, ymax + (ymax - ymin) * headroom_frac)


def fmt_money(x, _=None):
    if abs(x) >= 1_000_000: return f"${x/1_000_000:.1f}M"
    if abs(x) >= 1_000:     return f"${x/1_000:.0f}K"
    return f"${x:,.0f}"


def fmt_pct(x, _=None):
    return f"{x:.0f}%"


def save_chart(fig, path, *, transparent=True):
    if transparent:
        fig.savefig(path, dpi=DPI, bbox_inches="tight", transparent=True)
    else:
        fig.savefig(path, dpi=DPI, bbox_inches="tight",
                    facecolor=fig.get_facecolor())


def render_chart(
    # Required positional args — same names + order as procedure.sql parameters.
    v_entity_brand_id,
    v_entity_level_1_id,
    v_bc_category_id,
    v_country_id,
    v_cohort_start,
    v_cohort_end_incl,
    v_ad_group_type,
    v_sales_grain,
    v_initial_window_months,
    v_full_window_months,
    v_min_attributed_sales,
    *,
    figsize=FIGSIZE_DEFAULT,
    font_size=DATA_LABEL,
    headroom_frac=0.20,
    initial_label="Initial Window Sales per User",
    full_label="Full LTS Window per User",
    output_path="chart_1.png",
    warehouse="DEVELOPER_XL_WH",
):
    """Call the procedure, reshape the 1-row wide result into a two-bar
    comparison, and render the LTS per-user sales lift chart.

    Required args mirror the procedure parameters exactly. Kwargs are
    scaling/formatting controls defaulted to the source notebook's values;
    calling render_chart(<args>) with no kwargs reproduces the source PNG.
    """
    conn = iq.get_conn("snowflake", conn_params={"warehouse": warehouse})
    try:
        cur = conn.cursor()
        cur.execute(
            f"CALL SANDBOX_DB.DANIELHAN.a_20260601_a647a8("
            f"'{v_entity_brand_id}', '{v_entity_level_1_id}', '{v_bc_category_id}', "
            f"{v_country_id}, '{v_cohort_start}', '{v_cohort_end_incl}', "
            f"'{v_ad_group_type}', '{v_sales_grain}', "
            f"{v_initial_window_months}, {v_full_window_months}, "
            f"{v_min_attributed_sales})"
        )
        columns = [d[0].upper() for d in cur.description]
        df = pd.DataFrame(cur.fetchall(), columns=columns)
    finally:
        conn.close()

    # Reshape the single wide row into the two-bar comparison frame.
    chart_data = pd.DataFrame({
        "window": [initial_label, full_label],
        "sales_per_user": [
            float(df["INITIAL_WINDOW_SALES_PER_USER"].iloc[0]),
            float(df["FULL_WINDOW_SALES_PER_USER"].iloc[0]),
        ],
    })
    lift = float(df["LIFT_RATIO"].iloc[0])

    focal_idx = 1  # full LTS window is the focal (larger) bar
    bar_colors = [IC_GREEN if i == focal_idx else IC_DARKGREEN
                  for i in range(len(chart_data))]

    fig, ax = plt.subplots(figsize=figsize)
    ax.bar(chart_data["window"], chart_data["sales_per_user"],
           color=bar_colors, width=0.65)

    apply_ic_style(ax, fig)                      # bar chart → no grid
    pad_ylim_for_labels(ax, headroom_frac=headroom_frac)
    ax.set_xlim(-0.7, len(chart_data) - 0.3)

    for i, v in enumerate(chart_data["sales_per_user"]):
        is_focal = (i == focal_idx)
        ax.text(i, v, f"${round(v):,}",
                ha="center", va="bottom",
                fontsize=font_size + (1 if is_focal else 0),
                fontweight="bold" if is_focal else "normal",
                color=IC_GREEN if is_focal else IC_BLACK)

    # Lift annotation between the bars (inline, points at the data feature).
    mid_y = chart_data["sales_per_user"].iloc[0] * 0.5
    ax.annotate(f"{lift:.2f}x", xy=(0.5, mid_y), xytext=(0.5, mid_y),
                ha="center", va="center",
                fontsize=ANNOTATION, fontweight="bold", color=IC_GREEN)

    ax.set_xlabel("Measurement Window", fontsize=AXIS_TITLE, fontweight="bold")
    ax.set_ylabel("Avg Sales per User ($)", fontsize=AXIS_TITLE, fontweight="bold")
    ax.yaxis.set_major_formatter(FuncFormatter(lambda x, _=None: f"${round(x):,}"))

    fig.tight_layout()
    save_chart(fig, output_path)
    return fig


# SMOKE-TEST ENTRY ONLY — pinned SAMPLE CALL args so the promotion-time
# operator can verify chart.py reproduces the source PNG. Future reuse
# callers MUST `import render_chart` and call it with their own params; do
# NOT run `python chart.py` from a reuse context (it would render the
# SOURCE case's chart into your bundle folder).
if __name__ == "__main__":
    render_chart(
        v_entity_brand_id="",
        v_entity_level_1_id="267646",
        v_bc_category_id="",
        v_country_id=840,
        v_cohort_start="2025-01-01",
        v_cohort_end_incl="2025-03-31",
        v_ad_group_type="FEATURED_PRODUCT",
        v_sales_grain="L1",
        v_initial_window_months=3,
        v_full_window_months=12,
        v_min_attributed_sales=0,
        output_path=str(Path(__file__).parent / "chart_1.png"),
    )
    print("wrote chart_1.png")
