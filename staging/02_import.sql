-- Imports the four dataset files into the staging tables.
-- Run 01_tables.sql first. Start psql in the folder with the dataset files,
-- because the file names below have no path.
-- Don't run it in one transaction (psql -1), because VACUUM can't run in one.

\set ON_ERROR_STOP on

-- Start empty, otherwise a second run would load every row twice.
TRUNCATE staging.games, staging.users, staging.games_metadata, staging.recommendations;

\timing on

-- HEADER MATCH stops the import when the column names in the file are not
-- the same as in the table.
-- ENCODING is needed because psql on Windows can read files as WIN1252,
-- and that breaks characters like the trademark sign in game titles.

\echo 'games.csv'
\copy staging.games FROM 'games.csv' WITH (FORMAT csv, HEADER MATCH, ENCODING 'UTF8')

\echo 'users.csv'
\copy staging.users FROM 'users.csv' WITH (FORMAT csv, HEADER MATCH, ENCODING 'UTF8')

-- This file has one JSON object per line. The text format would change the
-- backslashes in the JSON, and normal csv would split on the commas. With a
-- quote and delimiter that never occur in the file, every line stays whole.
\echo 'games_metadata.json'
\copy staging.games_metadata FROM 'games_metadata.json' WITH (FORMAT csv, QUOTE E'\x01', DELIMITER E'\x02', ENCODING 'UTF8')

\echo 'recommendations.csv (the big one, this takes a while)'
\copy staging.recommendations FROM 'recommendations.csv' WITH (FORMAT csv, HEADER MATCH, ENCODING 'UTF8')

-- Updates the statistics, so PostgreSQL picks good plans for the checks.
\echo 'vacuum analyze'
VACUUM ANALYZE staging.games, staging.users, staging.games_metadata, staging.recommendations;

\timing off
