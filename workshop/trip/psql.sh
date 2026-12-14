#!/bin/sh
# Open a named workshop terminal:  workshop/trip/psql.sh A   (or B, or Observer)
# The name becomes the connection's application_name and its prompt.
name="${1:-A}"
exec docker exec -it -e PGAPPNAME="$name" -e PSQLRC=/workshop/trip/tools/psqlrc \
  -w / atm psql -U postgres -d acid_trip
