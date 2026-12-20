import json
from types import SimpleNamespace
from unittest.mock import patch

from streamlit_frontend.src import intent_parser
from streamlit_frontend.src.intent_parser import parse_user_intent


def fake_reply(text: str) -> SimpleNamespace:
    return SimpleNamespace(choices=[SimpleNamespace(message=SimpleNamespace(content=text), finish_reason="stop")])


def parse_with_reply(user_input: str, reply_text: str) -> dict:
    with patch.object(intent_parser.client.chat.completions, "create", return_value=fake_reply(reply_text)):
        return parse_user_intent(user_input)


def plain_name(user_input: str) -> dict:
    return {"player_name": user_input, "era": None, "position": None, "multiple_players": False}


def test_parses_filters_from_reply():
    reply = json.dumps({"player_name": "Kobe Bryant", "era": "1990s", "position": "Guard", "multiple_players": False})
    assert parse_with_reply("guards like Kobe from the 90s", reply) == {
        "player_name": "Kobe Bryant",
        "era": "1990s",
        "position": "Guard",
        "multiple_players": False,
    }


def test_empty_values_become_none():
    reply = json.dumps({"player_name": "", "era": "", "position": None, "multiple_players": True})
    assert parse_with_reply("Kobe and Shaq", reply) == {"player_name": None, "era": None, "position": None, "multiple_players": True}


def test_invalid_json_falls_back_to_plain_name():
    assert parse_with_reply("Kobe Bryant", "not json") == plain_name("Kobe Bryant")


def test_non_object_json_falls_back_to_plain_name():
    assert parse_with_reply("Kobe Bryant", "[1, 2]") == plain_name("Kobe Bryant")


def test_api_error_falls_back_to_plain_name():
    with patch.object(intent_parser.client.chat.completions, "create", side_effect=RuntimeError("down")):
        assert parse_user_intent(" Kobe Bryant ") == plain_name("Kobe Bryant")
