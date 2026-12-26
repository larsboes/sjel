# Rail evaluation

Use Python 3.13 in this offline uv project. The Rail CLI uses the Python standard
library. The training dependencies here are independent from the CLI.

The commands below run from `rail/model/`.

```sh
uv run --python 3.13 python ingest.py
```

[The source manifest](sources.json) fixes the upstream revision, byte sizes,
SHA-256 hashes, row counts and train/holdout assignment. Ingest verifies each file
in `~/.cache/sjel-rail/` and downloads the pinned release if needed. The August
and September 2026 releases are for fitting. October 2026 is the holdout.

Deutsche Bahn provides the Station Data and Timetables API data under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Piet Brömmel publishes
the [Deutsche Bahn Data](https://github.com/piebro/deutsche-bahn-data) monthly
processed releases [on Hugging Face](https://huggingface.co/datasets/piebro/deutsche-bahn-data).
Rail derives event distributions and evaluates them from those releases.

## Reproduce the baseline and transfer evaluation

```sh
uv run --python 3.13 python events.py
uv run --python 3.13 python baseline.py fit
uv run --python 3.13 python baseline.py export
uv run --python 3.13 python baseline.py score
uv run --python 3.13 python pairs.py build
uv run --python 3.13 python pairs.py score
```

Features use planned Europe/Berlin time. Training excludes outcome timestamps
at or past the holdout boundary. The monthly files contain DB's last published
times, with scheduled times carried through when no update was published. The
evaluation excludes the clock-change day, additional and replacement stops, and
rows without a scheduled record.

The historical distribution starts with arrival or departure, station EVA, train
category and run number, hour, and weekday. [The lookup levels](../connection_risk.py)
define the pooling order and the minimum sample at each level. Cancellations have
separate mass. MAE evaluates the median among operated stops. Brier score and
10-bin expected calibration error evaluate the predicted probability of a delay
above five minutes among those stops. The [full baseline report](results/baseline.json)
records both event types and the coverage.

The transfer evaluation samples planned arrivals and pairs each with eligible
departures at the same EVA by different trains. A pair misses if the arrival or
departure was cancelled or the final published time gap was under the assumed
boarding allowance. The report includes the arrival-only benchmark and the
two-distribution estimate. The ranking check groups pairs with the same incoming
stop and onward first station. It compares the largest scheduled gap with the
choices made by each probability method. [Cohort](results/transfer-cohort.json) ·
[Scores and calibration bins](results/transfer.json)

`baseline.py export` writes the read-only SQLite lookup to
`~/.cache/sjel-rail/history.sqlite`. The [artifact record](results/history-sqlite.json)
contains its measured size and SHA-256. The CLI opens this file using the standard
library when scoring a journey.

## Reproduce the selected model

On macOS, the LightGBM wheel needs `libomp` for offline fitting and scoring
(`brew install libomp`). Run these commands after the historical baseline and
October pairs exist.

```sh
uv run --python 3.13 python boosted.py fit
uv run --python 3.13 python boosted.py score
uv run --python 3.13 python boosted.py export
uv run --python 3.13 python pairs.py score --history "$HOME/.cache/sjel-rail/boosted-history.sqlite"
uv run --python 3.13 python plots.py
```

The classifier estimates a distribution over delays and cancellation. The lookup
blends that distribution with historical counts for train keys seen during
training. Unseen keys use the historical fallback levels. The final export writes
`boosted-history.sqlite` in the same cache as the historical lookup. Scoring
the full export reproduced the October pair-only export's results byte for byte.
[Full lookup size and SHA-256](results/boosted-history-sqlite.json)

| October metric | Empirical | Boosted |
| --- | ---: | ---: |
| Delay median MAE, matched sample | 2.760 min | 2.735 min |
| Brier for delay above 5 minutes, matched sample | 0.12509 | 0.11777 |
| Brier for a missed transfer | 0.11092 | 0.10472 |
| Held top-choice transfer, same next stop | 89.74% | 90.84% |

Choosing the largest scheduled gap held 90.17% of top choices. Its mean wait
was 25.95 minutes. The boosted choice averaged 22.70 minutes. The long-distance
delay sample had better probability scores and a higher median-delay MAE.

[Matched holdout results](results/boosted.json) ·
[Delay calibration](results/delay-calibration.svg) ·
[Transfer scores](results/boosted-transfer.json) ·
[Transfer calibration](results/transfer-calibration.svg)
