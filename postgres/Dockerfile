# Official postgres:17 (Docker Official Image, native arm64) + PostGIS 3.5.
# The official postgis/postgis repo publishes amd64 only; building on top of the
# multi-arch postgres image gives us a native arm64 PostGIS for Apple Silicon.
# Same PG17 data dir as postgres:17-alpine → existing pg_data volume mounts unchanged.
FROM postgres:17
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      postgresql-17-postgis-3 \
      postgresql-17-postgis-3-scripts \
      postgresql-17-pgvector \
 && rm -rf /var/lib/apt/lists/*
