# Decisions

What was decided in this repo, why, and what was not done.

## Constraints
- The live site runs on a Synology NAS in Docker. The NAS has no SFTP, `docker` needs its full path, and its hardware is slow.
- The Synology DSM reverse proxy sits in front of the app and adds the real client IP in `X-Forwarded-For`.
- Synology creates `@eaDir` metadata folders inside data folders.
- Python 3.12 and uv. Dependencies are in `pyproject.toml` with a committed `uv.lock`.

## Deploy by git pull on the NAS
- **Chosen:** `deploy.sh` pulls from GitHub on the NAS, then rebuilds the containers. It resets `.env_docker` before the pull to avoid merge conflicts. It copies the env file with `ssh cat`, and API keys come from the local `.env`. The env file on the NAS is set to mode 600.
- **Not chosen:** `scp` for the env file. Why: Synology has no SFTP.
- **Cost:** Only pushed code ships. A deploy of uncommitted work needs `--allow-dirty`, which deploys origin/BRANCH anyway.
- **Status:** active

## No own nginx, use the Synology reverse proxy
- **Chosen:** The Streamlit container is exposed directly, behind the DSM reverse proxy. The app reads the client IP from `X-Forwarded-For`, with `X-Real-Ip` as a second header. Streamlit runs with XSRF protection off for reverse proxy compatibility.
- **Not chosen:** An nginx container in Docker Compose. Why: DSM already adds the real client IP, so nginx was redundant. Docker NAT on Synology also replaced the real IP with the gateway address.
- **Status:** Supersedes the earlier nginx service.

## Vector search in Qdrant, one vector per player
- **Chosen:** Each player is one vector built from career stats, position, height and weight. Stats are scaled with `RobustScaler`. Position is one-hot (guard, forward, center) with weight 3, and a compound position such as "Guard-Forward" sets more than one bit.
- **Cost:** Changing the vector size means re-ingesting all data (`./deploy.sh --ingest`) and updating `QDRANT_VECTOR_SIZE` in the env files.
- **Status:** active

## Height and weight are part of the vector
- **Chosen:** Height (converted from "6-6" to inches) and weight were added as 2 more dimensions. They are shown in the career stats and similar players tables.
- **Status:** active

## Position and era filters are applied inside the Qdrant search
- **Chosen:** `search_similar_players` takes position and era and adds them as conditions to the Qdrant query. An era must be a valid decade format.
- **Status:** active

## The user's sentence is parsed by an LLM into filters
- **Chosen:** The Streamlit side sends the user's text to an OpenAI model with a fixed prompt. The model returns JSON with the player name, the era, the position and a flag for several players. The era and position describe the players in the results, not the named player. Settings for this are in the env file.
- **Why:** Inputs like "guards similar to Kobe from the 90s" need the player and the filters pulled apart.
- **Status:** active

## Both LLM calls use gpt-6-luna with reasoning effort none
- **Chosen:** `gpt-6-luna` for the analysis and the intent parser, `LLM_REASONING_EFFORT = "none"`, limits sent as `max_completion_tokens`.
- **Not chosen:** `gpt-4.1-mini`. Why: OpenAI shuts it down on 14.01.2027. Effort `low`. Why: reasoning tokens count against the 200-token limit and the analysis came back empty.
- **Cost:** The model takes no `temperature`, so the temperature settings are gone. `openai` moved from 1.59.6 to 2.14.0 (the old types have no `none`).
- **Status:** active

## Upsert to Qdrant in batches
- **Chosen:** Players are upserted in batches of 100.
- **Not chosen:** One request per player. Why: it caused a lot of HTTP overhead on the slow NAS.
- **Status:** active

## Data loading follows the NBA API limits
- **Chosen:** Fetching has a delay between calls (`NBA_API_RATE_LIMIT_DELAY`) and retries, and the worker count is a setting. Processing uses a process pool.
- **Status:** active

## Recent searches are an append-only file store
- **Chosen:** The backend records every search to a file store, capped at 5000 entries (newest kept), with a time-to-live setting. The frontend sends each search to the backend with a `record_search` call.
- **Not chosen:** Removing duplicate searches. Why: the store was changed to append-only, and `record_search` stores each search for analytics.
- **Status:** Supersedes the earlier version that removed duplicates.

## Geolocation logging lives in Streamlit
- **Chosen:** The client IP and location are logged on the Streamlit side, not in FastAPI.
- **Why:** It was easier to implement there.
- **Status:** active

## Streamlit reaches the API by Docker service name
- **Chosen:** Compose sets `FAST_API_HOST=nba-app` for the Streamlit container.
- **Why:** `.env_docker` holds `0.0.0.0`, which cannot be reached from another container.
- **Status:** active

## Qdrant client is async
- **Chosen:** The Qdrant integration uses the async client.
- **Status:** active

## uv for dependencies
- **Chosen:** `pyproject.toml` with a committed `uv.lock`. The Dockerfile installs into the system Python (`UV_PROJECT_ENVIRONMENT=/usr/local`) with a cached dependency layer. Python is pinned to the minor version 3.12.
- **Status:** active

## Every setting is required
- **Chosen:** No setting has a default in `shared/config.py`. A missing key stops the app at startup with its name. `.env_EXAMPLE` lists every key with one comment. The data paths are not settings: they follow from where the code runs (`/app` in Docker, else the repo folder).
- **Not chosen:** Defaults in code. Why: a default hides a missing key. `MAX_WORKERS` had `min(1, cpu_count)` as default, which is always 1.
- **Status:** active
