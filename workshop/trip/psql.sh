#!/bin/sh
# Open a workshop terminal; optionally pass a name such as A or B.
# The name becomes the connection's application_name and its prompt.
name="${1:-Workshop}"
exec docker exec -it -e PGAPPNAME="$name" -e PSQLRC=/workshop/trip/tools/psqlrc \
  -w / acid-trip psql -U postgres -d acid_trip
