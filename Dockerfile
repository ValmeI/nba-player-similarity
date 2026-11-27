# Use an official Python runtime as a base image
FROM python:3.12-slim

# Copy uv binary from official image
COPY --from=ghcr.io/astral-sh/uv:0.11 /uv /uvx /bin/

# Set the working directory
WORKDIR /app

# Install dependencies first (cached layer)
# Install into the system Python so the CMD finds uvicorn and streamlit
ENV UV_PROJECT_ENVIRONMENT=/usr/local
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project --no-cache

# Copy the project into the container
COPY . /app

# Expose FastAPI and Streamlit ports
EXPOSE 8000
EXPOSE 8501

# Start both FastAPI and Streamlit
CMD ["sh", "-c", "uvicorn backend.run_backend_server_main:app --host 0.0.0.0 --port 8000 & streamlit run streamlit_frontend/src/app.py --server.port=8501 --server.address=0.0.0.0 --server.headless true"]
