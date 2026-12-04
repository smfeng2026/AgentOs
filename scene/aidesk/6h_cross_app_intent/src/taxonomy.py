"""Label taxonomy loader — single source of truth for canonical categories / enums."""
import copy
import hashlib
import json

from src.utils import load_yaml

DEFAULT_PATH = "config/label_taxonomy.yaml"


class Taxonomy:
    def __init__(self, data, path=None):
        self.data = data
        self.path = path
        self.categories = list(data["categories"])
        self.event_relations = list(data["event_relations"])
        self.intent_status = list(data["intent_status"])
        self.confidence = list(data["confidence"])
        self.purpose = {k: list(v) for k, v in data["purpose"].items()}
        canonical = json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        self.revision = hashlib.sha256(canonical.encode("utf-8")).hexdigest()

    @classmethod
    def load(cls, path=DEFAULT_PATH):
        return cls(load_yaml(path), path=path)

    def valid_category(self, category):
        return category in self.categories

    def valid_purpose(self, category, purpose):
        return category in self.purpose and purpose in self.purpose[category]

    def purposeful_categories(self):
        """Categories that have a real purpose vocabulary (not just `unknown`)."""
        return [c for c, v in self.purpose.items() if set(v) - {"unknown"}]

    def brief(self):
        """Compact dict injected into planner / annotator / adjudicator payloads."""
        return {
            "intent_category": self.categories,
            "intent_status": self.intent_status,
            "confidence_level": self.confidence,
            "event_relation": self.event_relations,
            "purpose_by_category": self.purpose,
        }

    def sft_contract(self):
        """Closed-vocabulary instructions shared by SFT training and inference."""
        purpose_lines = "\n".join(f"- {category}: {' / '.join(self.purpose[category])}"
                                  for category in self.categories if category in self.purpose)
        return (
            "标签枚举（必须严格遵守；"
            f"taxonomy_sha256={self.revision}）：\n"
            f"- category 只能取：{' / '.join(self.categories)}\n"
            f"- status 只能取：{' / '.join(self.intent_status)}\n"
            f"- confidence_level 只能取：{' / '.join(self.confidence)}\n"
            "- purpose 必须属于该 category 对应的封闭词表，不得混用其他类别的词：\n"
            f"{purpose_lines}\n"
            "无法从事件证明 purpose，或候选值不属于当前 category 时，purpose 一律输出 unknown。"
        )

    def compact_contract(self):
        """Closed-vocabulary contract for the V5 compact protocol (no sha, no definitions).

        The full sft_contract() carries a 64-char taxonomy hash and prose; V5 keeps only
        the enums (lineage hashes live in run configs / protocol.json instead).
        """
        purpose_lines = "; ".join(f"{c}: {'/'.join(self.purpose[c])}"
                                  for c in self.categories if c in self.purpose)
        return (
            "标签封闭词表（严格遵守）："
            f"category={'/'.join(self.categories)}；"
            f"status={'/'.join(self.intent_status)}；"
            f"confidence_level={'/'.join(self.confidence)}；"
            f"purpose按category取：{purpose_lines}。"
            "无法从事件证明purpose时一律unknown。"
        )

    def ensure_sft_contract(self, prompt):
        """Append or refresh the contract, including datasets exported by older taxonomy versions."""
        marker = "标签枚举（必须严格遵守"
        base = prompt.partition(marker)[0] if marker in prompt else prompt
        return base.rstrip() + "\n\n" + self.sft_contract()

    def repair_prediction(self, prediction):
        """Return a copy with invalid category-purpose pairs conservatively changed to unknown."""
        repaired = copy.deepcopy(prediction)
        stats = {"purpose_fallback_count": 0, "invalid_category_count": 0}
        intents = repaired.get("intents") if isinstance(repaired, dict) else []
        for intent in intents if isinstance(intents, list) else []:
            if not isinstance(intent, dict):
                continue
            if not self.valid_category(intent.get("category")):
                stats["invalid_category_count"] += 1
            if not self.valid_purpose(intent.get("category"), intent.get("purpose")):
                intent["purpose"] = "unknown"
                stats["purpose_fallback_count"] += 1
        return repaired, stats
