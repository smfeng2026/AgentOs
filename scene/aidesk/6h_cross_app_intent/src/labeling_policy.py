"""Single source for the shared labelling policy used by agents and SFT exports."""
from src.utils import read_text, load_yaml
from src.taxonomy import Taxonomy

POLICY_PATH = "prompts/labeling_policy.txt"
PURPOSE_DEFINITIONS_PATH = "config/purpose_definitions.yaml"


def labeling_policy():
    return read_text(POLICY_PATH)


def purpose_semantic_contract(path=PURPOSE_DEFINITIONS_PATH):
    definitions = load_yaml(path)["purpose"]
    lines = ["purpose 语义边界（证据不足一律 unknown）："]
    for category, items in definitions.items():
        for purpose, spec in items.items():
            lines.append(f"- {category}:{purpose}={spec['definition']}")
    return "\n".join(lines)


def sft_system_prompt(taxonomy=None):
    base = read_text("prompts/sft_system.txt").rstrip() + "\n\n" + labeling_policy()
    base = (taxonomy or Taxonomy.load()).ensure_sft_contract(base)
    return base + "\n\n" + purpose_semantic_contract()


def sft_system_prompt_v5(taxonomy=None):
    """Short system prompt for the V5 compact protocol (docs/输入输出协议优化方案.md).

    Labelling policy and purpose semantics are internalised by SFT data; only the
    protocol description and the closed vocabulary stay in the prompt.
    """
    base = read_text("prompts/sft_system_v5.txt").rstrip()
    return base + "\n" + (taxonomy or Taxonomy.load()).compact_contract()
