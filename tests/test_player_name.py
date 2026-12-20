from pathlib import Path

import pytest

from backend.src import player_real_name
from backend.src.player_real_name import get_player_from_aliases, get_real_player_name
from backend.utils.fuzz_utils import find_all_potential_matches

THRESHOLD = 50
STATS_FILES = [
    "LeBron_James_career_stats.parquet",
    "Kobe_Bryant_career_stats.parquet",
    "Jaylen_Brown_career_stats.parquet",
    "Jaylen_Clark_career_stats.parquet",
]


def test_alias_matches_nickname_in_any_case():
    assert get_player_from_aliases("shaq") == "Shaquille O'Neal"


def test_alias_matches_full_name():
    assert get_player_from_aliases("Ray Allen") == "Ray Allen"


def test_alias_unknown_name_gives_none():
    assert get_player_from_aliases("Nobody Atall") is None


def test_single_substring_match_scores_100():
    result = find_all_potential_matches("Kobe", STATS_FILES, THRESHOLD)
    assert result["potential_matches"] == [{"full_name": "kobe bryant", "score": 100}]


def test_several_substring_matches_ask_to_be_more_specific():
    result = find_all_potential_matches("Jaylen", STATS_FILES, THRESHOLD)
    assert "error" in result
    assert result["matches"] == ["jaylen brown", "jaylen clark"]


def test_typo_matches_by_fuzzy_score():
    result = find_all_potential_matches("Lebrn Jmes", STATS_FILES, THRESHOLD)
    assert result["potential_matches"][0]["full_name"] == "lebron james"


@pytest.fixture
def stats_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    for name in STATS_FILES:
        (tmp_path / name).touch()
    monkeypatch.setattr(player_real_name.settings, "FUZZ_THRESHOLD_LOCAL_NAME", THRESHOLD)
    monkeypatch.setattr(type(player_real_name.settings), "RAW_NBA_DATA_PATH", property(lambda _: str(tmp_path)))
    return tmp_path


def test_real_name_from_alias(stats_dir: Path):
    assert get_real_player_name("Black Mamba") == {"target": "Black Mamba", "player_name": "Kobe Bryant"}


def test_real_name_from_stats_file(stats_dir: Path):
    assert get_real_player_name("lebrn jmes")["player_name"] == "LeBron James"


def test_real_name_vague_input_returns_error(stats_dir: Path):
    assert "error" in get_real_player_name("Jaylen")
