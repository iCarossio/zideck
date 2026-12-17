#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = [
#   "fsrs==6.3.4",
# ]
# ///
"""Generate FSRS-6 reference test vectors from the official `fsrs` Python package.

Run with:
    uv run --with fsrs==6.3.4 tools/gen_fsrs_vectors.py
or:
    uv run tools/gen_fsrs_vectors.py

Writes `HanziKit/Tests/HanziKitTests/Fixtures/fsrs_vectors.json`.
"""

from __future__ import annotations

import importlib.metadata
import json
import random
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from fsrs import Card, Rating, Scheduler
from fsrs.scheduler import DEFAULT_PARAMETERS

PINNED_PACKAGE = "fsrs"
PINNED_VERSION = "6.3.4"
DESIRED_RETENTION = 0.9
MAXIMUM_INTERVAL = 36500
SEED = 20261215
BASE_DATETIME = datetime(2026, 1, 1, 12, 0, 0, tzinfo=timezone.utc)

RATING_BY_INT: dict[int, Rating] = {
    1: Rating.Again,
    2: Rating.Hard,
    3: Rating.Good,
    4: Rating.Easy,
}


def make_scheduler() -> Scheduler:
    return Scheduler(
        parameters=DEFAULT_PARAMETERS,
        desired_retention=DESIRED_RETENTION,
        learning_steps=(),
        relearning_steps=(),
        maximum_interval=MAXIMUM_INTERVAL,
        enable_fuzzing=False,
    )


def run_sequence(
    scheduler: Scheduler,
    name: str,
    kind: str,
    steps: list[tuple[int, int]],
) -> dict[str, Any]:
    """Replay `(rating_int, elapsed_seconds)` pairs through the reference scheduler."""
    card = Card()
    current_dt = BASE_DATETIME
    reviews: list[dict[str, Any]] = []

    for index, (rating_int, elapsed_seconds) in enumerate(steps):
        if index == 0:
            if elapsed_seconds != 0:
                raise ValueError(f"{name}: first review must have elapsed_seconds == 0")
        else:
            current_dt = current_dt + timedelta(seconds=elapsed_seconds)

        retrievability_before = float(
            scheduler.get_card_retrievability(card, current_datetime=current_dt)
        )
        rating = RATING_BY_INT[rating_int]
        card, _ = scheduler.review_card(card, rating, review_datetime=current_dt)

        delta = card.due - current_dt
        if delta.seconds != 0 or delta.microseconds != 0:
            raise AssertionError(
                f"{name}[{index}]: expected whole-day interval, got {delta!r}"
            )
        interval_days = delta.days
        if not (1 <= interval_days <= MAXIMUM_INTERVAL):
            raise AssertionError(
                f"{name}[{index}]: interval {interval_days} out of [1, {MAXIMUM_INTERVAL}]"
            )

        assert card.stability is not None
        assert card.difficulty is not None

        reviews.append(
            {
                "rating": rating_int,
                "elapsed_seconds": elapsed_seconds,
                "retrievability_before": retrievability_before,
                "stability": float(card.stability),
                "difficulty": float(card.difficulty),
                "interval_days": interval_days,
            }
        )

    return {
        "name": name,
        "kind": kind,
        "reviews": reviews,
    }


def run_scheduled_sequence(
    scheduler: Scheduler,
    name: str,
    kind: str,
    ratings: list[int],
    gap_mode: str,
) -> dict[str, Any]:
    """Build a sequence whose gaps depend on the previous scheduled interval."""
    card = Card()
    current_dt = BASE_DATETIME
    reviews: list[dict[str, Any]] = []
    prev_interval_days = 0

    for index, rating_int in enumerate(ratings):
        if index == 0:
            elapsed_seconds = 0
        elif gap_mode == "on_time":
            elapsed_seconds = prev_interval_days * 86400
        elif gap_mode == "early":
            early_days = max(1, prev_interval_days // 2)
            elapsed_seconds = early_days * 86400
        elif gap_mode == "late":
            late_days = max(prev_interval_days + 2, prev_interval_days * 3)
            elapsed_seconds = late_days * 86400
        else:
            raise ValueError(f"Unknown gap_mode: {gap_mode}")

        current_dt = current_dt + timedelta(seconds=elapsed_seconds)
        retrievability_before = float(
            scheduler.get_card_retrievability(card, current_datetime=current_dt)
        )
        rating = RATING_BY_INT[rating_int]
        card, _ = scheduler.review_card(card, rating, review_datetime=current_dt)

        delta = card.due - current_dt
        assert delta.seconds == 0 and delta.microseconds == 0
        interval_days = delta.days
        prev_interval_days = interval_days

        assert card.stability is not None
        assert card.difficulty is not None

        reviews.append(
            {
                "rating": rating_int,
                "elapsed_seconds": elapsed_seconds,
                "retrievability_before": retrievability_before,
                "stability": float(card.stability),
                "difficulty": float(card.difficulty),
                "interval_days": interval_days,
            }
        )

    return {
        "name": name,
        "kind": kind,
        "reviews": reviews,
    }


def generate_random_sequence(
    scheduler: Scheduler,
    rng: random.Random,
    seq_index: int,
) -> dict[str, Any]:
    """Generate a seeded random sequence covering all grades and gap types."""
    card = Card()
    current_dt = BASE_DATETIME
    reviews: list[dict[str, Any]] = []
    prev_interval_days = 1
    length = rng.randint(8, 18)

    for step_index in range(length):
        rating_int = rng.choices([1, 2, 3, 4], weights=[2, 2, 4, 2], k=1)[0]
        if step_index == 0:
            elapsed_seconds = 0
        else:
            gap_kind = rng.choices(
                ["same_day", "early", "on_time", "late", "long_gap"],
                weights=[2, 2, 3, 2, 1],
                k=1,
            )[0]
            if gap_kind == "same_day":
                elapsed_seconds = rng.choice([0, 60, 600, 3600, 14400, 43200, 86399])
            elif gap_kind == "early":
                max_early = max(1, prev_interval_days - 1)
                early_days = rng.randint(1, max_early)
                elapsed_seconds = early_days * 86400 + rng.randint(0, 43200)
            elif gap_kind == "on_time":
                elapsed_seconds = prev_interval_days * 86400
            elif gap_kind == "late":
                extra = rng.randint(1, max(3, min(prev_interval_days * 3, 90)))
                elapsed_seconds = (prev_interval_days + extra) * 86400 + rng.randint(
                    0, 43200
                )
            else:
                long_days = rng.randint(30, 500)
                elapsed_seconds = long_days * 86400

        current_dt = current_dt + timedelta(seconds=elapsed_seconds)
        retrievability_before = float(
            scheduler.get_card_retrievability(card, current_datetime=current_dt)
        )
        rating = RATING_BY_INT[rating_int]
        card, _ = scheduler.review_card(card, rating, review_datetime=current_dt)

        delta = card.due - current_dt
        assert delta.seconds == 0 and delta.microseconds == 0
        interval_days = delta.days
        prev_interval_days = interval_days

        assert card.stability is not None
        assert card.difficulty is not None

        reviews.append(
            {
                "rating": rating_int,
                "elapsed_seconds": elapsed_seconds,
                "retrievability_before": retrievability_before,
                "stability": float(card.stability),
                "difficulty": float(card.difficulty),
                "interval_days": interval_days,
            }
        )

    return {
        "name": f"random_{seq_index:02d}",
        "kind": "random",
        "reviews": reviews,
    }


def build_vectors() -> dict[str, Any]:
    installed_version = importlib.metadata.version(PINNED_PACKAGE)
    if installed_version != PINNED_VERSION:
        raise RuntimeError(
            f"Expected {PINNED_PACKAGE}=={PINNED_VERSION}, got {installed_version}"
        )

    scheduler = make_scheduler()
    sequences: list[dict[str, Any]] = []

    # Targeted deterministic sequences covering all grades, lapses, same-day, early, late, and bounds.
    sequences.append(
        run_sequence(
            scheduler,
            "all_again_daily",
            "all_again",
            [(1, 0)] + [(1, 86400)] * 11,
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "all_again_mixed_gaps",
            "all_again",
            [
                (1, 0),
                (1, 3600),
                (1, 86400),
                (1, 86400 * 3),
                (1, 600),
                (1, 86400 * 10),
                (1, 86400 * 30),
                (1, 86400),
            ],
        )
    )
    sequences.append(
        run_scheduled_sequence(
            scheduler,
            "all_hard_on_time",
            "all_hard",
            [2] * 12,
            gap_mode="on_time",
        )
    )
    sequences.append(
        run_scheduled_sequence(
            scheduler,
            "all_good_on_time",
            "all_good",
            [3] * 12,
            gap_mode="on_time",
        )
    )
    sequences.append(
        run_scheduled_sequence(
            scheduler,
            "all_easy_on_time_to_cap",
            "all_easy",
            [4] * 14,
            gap_mode="on_time",
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "same_day_all_grades",
            "same_day",
            [
                (3, 0),
                (1, 60),
                (2, 600),
                (3, 3600),
                (4, 14400),
                (3, 86399),
                (2, 86400),
                (4, 0),
                (1, 43200),
                (3, 86400 * 2),
            ],
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "same_day_boundary_23h59m59s_vs_24h",
            "same_day",
            [
                (3, 0),
                (3, 86399),
                (3, 86400),
                (2, 86400 * 2 - 1),
                (4, 86400 * 2),
                (1, 86399),
                (1, 86400),
            ],
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "long_gaps_and_recovery",
            "long_gaps",
            [
                (3, 0),
                (3, 86400 * 30),
                (3, 86400 * 180),
                (4, 86400 * 365),
                (1, 86400 * 730),
                (3, 86400 * 1),
                (3, 86400 * 5),
                (2, 86400 * 120),
                (4, 86400 * 1000),
                (3, 86400 * 1825),
            ],
        )
    )
    sequences.append(
        run_scheduled_sequence(
            scheduler,
            "early_reviews_all_grades",
            "early_reviews",
            [4, 3, 2, 3, 4, 3, 2, 1, 3, 4, 3, 2],
            gap_mode="early",
        )
    )
    sequences.append(
        run_scheduled_sequence(
            scheduler,
            "late_reviews_all_grades",
            "late_reviews",
            [3, 3, 4, 2, 3, 1, 3, 4, 2, 3],
            gap_mode="late",
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "high_stability_lapses",
            "lapses",
            [
                (4, 0),
                (4, 86400 * 8),
                (4, 86400 * 40),
                (3, 86400 * 150),
                (1, 86400 * 300),
                (3, 86400 * 1),
                (3, 86400 * 4),
                (3, 86400 * 14),
                (1, 86400 * 40),
                (2, 86400 * 2),
                (4, 86400 * 10),
            ],
        )
    )
    sequences.append(
        run_sequence(
            scheduler,
            "difficulty_extremes",
            "difficulty_clamping",
            [
                (1, 0),
                (1, 86400),
                (1, 86400),
                (1, 86400),
                (1, 86400),
                (4, 86400),
                (4, 86400 * 2),
                (4, 86400 * 5),
                (4, 86400 * 15),
                (4, 86400 * 45),
                (4, 86400 * 120),
                (4, 86400 * 300),
            ],
        )
    )

    # Seeded random sequences (48 -> total 60 sequences).
    rng = random.Random(SEED)
    for seq_index in range(1, 49):
        sequences.append(generate_random_sequence(scheduler, rng, seq_index))

    return {
        "reference_package": PINNED_PACKAGE,
        "reference_version": installed_version,
        "algorithm": "FSRS-6",
        "parameters": [float(p) for p in scheduler.parameters],
        "desired_retention": float(scheduler.desired_retention),
        "maximum_interval": int(scheduler.maximum_interval),
        "enable_fuzzing": bool(scheduler.enable_fuzzing),
        "learning_steps_seconds": [
            int(step.total_seconds()) for step in scheduler.learning_steps
        ],
        "relearning_steps_seconds": [
            int(step.total_seconds()) for step in scheduler.relearning_steps
        ],
        "seed": SEED,
        "sequences": sequences,
    }


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    output_path = (
        repo_root
        / "HanziKit"
        / "Tests"
        / "HanziKitTests"
        / "Fixtures"
        / "fsrs_vectors.json"
    )
    output_path.parent.mkdir(parents=True, exist_ok=True)
    payload = build_vectors()
    output_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    total_reviews = sum(len(seq["reviews"]) for seq in payload["sequences"])
    print(
        f"Wrote {len(payload['sequences'])} sequences ({total_reviews} reviews) "
        f"using {payload['reference_package']}=={payload['reference_version']} "
        f"to {output_path}"
    )


if __name__ == "__main__":
    main()
