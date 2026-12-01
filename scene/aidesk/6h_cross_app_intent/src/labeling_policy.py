"""Single source for the shared labelling policy used by agents and SFT exports."""
from src.utils import read_text
from src.taxonomy import Taxonomy

POLICY_PATH = "prompts/labeling_policy.txt"


def labeling_policy():
    return read_text(POLICY_PATH)


def sft_system_prompt(taxonomy=None):
    base = read_text("prompts/sft_system.txt").rstrip() + "\n\n" + labeling_policy()
    return (taxonomy or Taxonomy.load()).ensure_sft_contract(base)
