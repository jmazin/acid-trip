param(
    [string]$Name = 'Workshop'
)

docker exec -it -e "PGAPPNAME=$Name" -e PSQLRC=/workshop/trip/tools/psqlrc `
    -w / acid-trip psql -U postgres -d acid_trip
exit $LASTEXITCODE
