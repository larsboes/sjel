"""Render held-out probability calibration from the recorded measurements."""

import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt

RESULTS = Path(__file__).resolve().parent / "results"
plt.rcParams["svg.hashsalt"] = "sjel-rail-calibration"


def read(name):
    return json.loads((RESULTS / name).read_text())


def draw(axis, series, title):
    axis.plot(
        [0, 1],
        [0, 1],
        color="#727272",
        linestyle="--",
        linewidth=1.2,
        label="Perfect calibration",
    )
    for label, bins in series.items():
        points = [
            (row["mean_predicted"], row["mean_observed"])
            for row in bins
            if row["count"]
        ]
        axis.plot(*zip(*points), marker="o", markersize=4, linewidth=1.6, label=label)
    axis.set(
        title=title,
        xlim=(-0.025, 1.025),
        ylim=(-0.025, 1.025),
        xlabel="Mean forecast probability",
        ylabel="Observed fraction",
    )
    axis.set_aspect("equal")
    axis.grid(alpha=0.2)
    axis.legend(frameon=False, loc="lower right", fontsize=8)


def save(figure, name):
    path = RESULTS / name
    figure.savefig(path, metadata={"Date": None})
    path.write_text(
        "\n".join(line.rstrip() for line in path.read_text().splitlines()) + "\n"
    )
    plt.close(figure)


def main():
    delay = read("boosted.json")
    figure, axes = plt.subplots(1, 2, figsize=(9.5, 4.5), layout="constrained")
    figure.suptitle("Delays above five minutes · October 2026 holdout")
    for event, axis in zip(("arrival", "departure"), axes):
        scores = delay["slices"][event]
        draw(
            axis,
            {
                "Historical lookup": scores["empirical_baseline"]["bins"],
                "Boosted blend": scores["boosted_blend"]["bins"],
            },
            event.capitalize(),
        )
    save(figure, "delay-calibration.svg")

    transfer = read("transfer.json")["miss_probability"]
    boosted_transfer = read("boosted-transfer.json")["miss_probability"]
    figure, axis = plt.subplots(figsize=(5.5, 5), layout="constrained")
    draw(
        axis,
        {
            "Scheduled departure": transfer["arrival_only"]["bins"],
            "With onward cancellation": transfer["arrival_and_onward_cancellation"][
                "bins"
            ],
            "Two historical distributions": transfer[
                "independent_arrival_and_departure"
            ]["bins"],
            "Two boosted distributions": boosted_transfer[
                "independent_arrival_and_departure"
            ]["bins"],
        },
        "Missed transfers · October 2026 holdout",
    )
    save(figure, "transfer-calibration.svg")


if __name__ == "__main__":
    main()
