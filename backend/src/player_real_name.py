from shared.utils.app_logger import logger
from backend.utils.fuzz_utils import find_all_potential_matches
import json
from typing import Any
import os
from shared.config import settings
from pprint import pformat

with open(os.path.join(os.path.dirname(__file__), "player_aliases.json"), encoding="utf-8") as aliases_file:
    PLAYERS_ALIASES: list[dict[str, Any]] = json.load(aliases_file)


def get_player_from_aliases(user_input_player_name: str) -> str | None:
    for player in PLAYERS_ALIASES:
        logger.debug(f"Checking aliases for player: {player} and user input: {user_input_player_name}")
        if player["full_name"].lower() == user_input_player_name.lower():
            logger.info(f'Exact match found for "{player["full_name"]}" of user input "{user_input_player_name}"')
            return player["full_name"]
        elif any(alias.lower() == user_input_player_name.lower() for alias in player["aliases"]):
            logger.info(f'Full match found for "{player["full_name"]}" of user input "{user_input_player_name}"')
            return player["full_name"]
    logger.debug(f'No aliases match found for "{user_input_player_name}"')
    return None


def get_player_from_local_files(user_input_player_name: str, data_dir: str) -> dict:
    files: list = os.listdir(data_dir)
    potential_matches = find_all_potential_matches(user_input_player_name, files, settings.FUZZ_THRESHOLD_LOCAL_NAME)
    return potential_matches


def get_real_player_name(user_input_player_name: str) -> dict:

    alias_match = get_player_from_aliases(user_input_player_name)
    if alias_match:
        return {"target": user_input_player_name, "player_name": alias_match}

    potential_matches = get_player_from_local_files(user_input_player_name, settings.RAW_NBA_DATA_PATH)

    # idea is that if user input is too vague, we return potential matches and ask user to be more specific
    if potential_matches.get("error"):
        return potential_matches

    all_matches = []
    if potential_matches:
        first_full_name = potential_matches["potential_matches"][0]["full_name"]
    else:
        first_full_name = user_input_player_name

    if potential_matches:
        logger.debug(
            f"Potential matches from local files for {user_input_player_name}: \n{pformat(potential_matches, indent=1)}"
        )
        for match in potential_matches["potential_matches"]:
            player_name = match["full_name"]
            alias_match = get_player_from_aliases(player_name)
            if alias_match:
                all_matches.append(alias_match)
                return {"target": user_input_player_name, "player_name": alias_match}

    final_full_name = all_matches[0] if all_matches else first_full_name
    logger.debug(f"Final full name: {final_full_name} from user input: {user_input_player_name}")
    return {"target": user_input_player_name, "player_name": final_full_name}

