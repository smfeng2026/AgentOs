"""Purpose-field weighting helpers for SFT.

The ordinary causal-LM loss is dominated by event labels/facts; purpose values are only a few
tokens. These helpers locate purpose value spans and build token weights without changing the
masked assistant-only supervision contract.
"""
import re

import torch
import torch.nn.functional as F

PURPOSE_VALUE_RE = re.compile(r'"purpose"\s*:\s*"((?:\\.|[^"\\])*)"')


def purpose_value_spans(assistant_text):
    """Return char spans of purpose values inside an assistant JSON string."""
    return [(m.start(1), m.end(1)) for m in PURPOSE_VALUE_RE.finditer(assistant_text)]


def build_label_weights(labels, offsets, assistant_start, assistant_text, purpose_weight=1.0):
    """Build token weights: 0 for masked tokens, 1 for normal supervised tokens,
    purpose_weight for purpose value tokens. Offsets are tokenizer char offsets."""
    weights = [0.0 if label == -100 else 1.0 for label in labels]
    if purpose_weight == 1.0 or assistant_start < 0:
        return weights
    for start, end in purpose_value_spans(assistant_text):
        start += assistant_start
        end += assistant_start
        for i, (tok_start, tok_end) in enumerate(offsets):
            if labels[i] != -100 and tok_start < end and tok_end > start:
                weights[i] = float(purpose_weight)
    return weights


def weighted_causal_lm_loss(logits, labels, weights):
    """Weighted next-token CE. weights must already be shifted-aligned by caller."""
    shift_logits = logits[..., :-1, :].contiguous()
    shift_labels = labels[..., 1:].contiguous()
    shift_weights = weights[..., 1:].contiguous()
    losses = F.cross_entropy(
        shift_logits.view(-1, shift_logits.size(-1)),
        shift_labels.view(-1),
        reduction="none",
        ignore_index=-100,
    )
    flat_weights = shift_weights.view(-1)
    denom = flat_weights.sum()
    if denom.item() == 0:
        return shift_logits.sum() * 0.0
    return (losses * flat_weights).sum() / denom
