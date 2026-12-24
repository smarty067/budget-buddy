"""Controlled ML retraining & evaluation pipeline for Budget Buddy (Python/scikit-learn).

Evaluates candidate models against the current active baseline before promotion.
Never auto-deploys a model that scores lower than the baseline.
"""

from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple


@dataclass
class EvaluationMetrics:
    accuracy: float
    precision: float
    recall: float
    f1: float
    sample_count: int


def validate_training_records(records: List[Dict]) -> List[Dict]:
    """Filter to validated labelled examples with positive amounts and non-empty labels."""
    cleaned = []
    for row in records:
        if not row.get("is_validated", True):
            continue
        label = str(row.get("corrected_label") or "").strip()
        location = str(row.get("location") or "").strip()
        amount = float(row.get("amount") or 0)
        if not label or not location or amount <= 0:
            continue
        cleaned.append(
            {
                "label": label,
                "location": location.lower(),
                "amount": amount,
            }
        )
    return cleaned


def should_promote_candidate(
    candidate: EvaluationMetrics,
    baseline_accuracy: Optional[float],
    baseline_f1: Optional[float],
) -> Tuple[bool, str]:
    """Promotion gate: reject worse-performing candidates."""
    base_acc = baseline_accuracy or 0.0
    base_f1 = baseline_f1 or 0.0
    if candidate.accuracy < base_acc or candidate.f1 < base_f1:
        return (
            False,
            f"Rejected: candidate (acc={candidate.accuracy:.3f}, f1={candidate.f1:.3f}) "
            f"underperformed baseline (acc={base_acc:.3f}, f1={base_f1:.3f}).",
        )
    if candidate.accuracy < 0.50:
        return (
            False,
            f"Rejected: candidate accuracy {candidate.accuracy:.3f} below 0.50 minimum.",
        )
    return (
        True,
        f"Approved: candidate (acc={candidate.accuracy:.3f}, f1={candidate.f1:.3f}).",
    )
