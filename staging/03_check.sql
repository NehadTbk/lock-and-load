-- Checks the imported data. Only reads, changes nothing.
-- Run after 02_import.sql.

\set ON_ERROR_STOP on
\timing on

-- More memory for the sorts and joins, only for this session.
SET work_mem = '256MB';

-- The expected numbers are the lines in each file, without the header.
\echo 'Row counts'
SELECT file, expected, loaded, loaded = expected AS ok
FROM (
    SELECT 'games.csv' AS file, 50872 AS expected, count(*) AS loaded FROM staging.games
    UNION ALL
    SELECT 'users.csv', 14306064, count(*) FROM staging.users
    UNION ALL
    SELECT 'games_metadata.json', 50872, count(*) FROM staging.games_metadata
    UNION ALL
    SELECT 'recommendations.csv', 41154794, count(*) FROM staging.recommendations
) AS counts;

-- With the full files every number is 0, except the last one: 21 reviews
-- where the user had already reviewed that game. Those are in the dataset
-- itself, so the import is fine. They have to be handled before the final tables.
\echo 'Id problems'
SELECT 'duplicate app_id in games' AS problem, count(*) - count(DISTINCT app_id) AS found
FROM staging.games
UNION ALL
SELECT 'duplicate app_id in games_metadata', count(*) - count(DISTINCT data->>'app_id')
FROM staging.games_metadata
UNION ALL
SELECT 'games without metadata', count(*)
FROM staging.games g
WHERE NOT EXISTS (SELECT 1 FROM staging.games_metadata m WHERE (m.data->>'app_id')::integer = g.app_id)
UNION ALL
SELECT 'metadata without game', count(*)
FROM staging.games_metadata m
WHERE NOT EXISTS (SELECT 1 FROM staging.games g WHERE g.app_id = (m.data->>'app_id')::integer)
UNION ALL
SELECT 'duplicate user_id in users', count(*) - count(DISTINCT user_id)
FROM staging.users
UNION ALL
SELECT 'duplicate review_id in recommendations', count(*) - count(DISTINCT review_id)
FROM staging.recommendations
UNION ALL
SELECT 'reviews without game', count(*)
FROM staging.recommendations r
WHERE NOT EXISTS (SELECT 1 FROM staging.games g WHERE g.app_id = r.app_id)
UNION ALL
SELECT 'reviews without user', count(*)
FROM staging.recommendations r
WHERE NOT EXISTS (SELECT 1 FROM staging.users u WHERE u.user_id = r.user_id)
UNION ALL
SELECT 'extra reviews by the same user for the same game', coalesce(sum(n - 1), 0)
FROM (
    SELECT count(*) AS n
    FROM staging.recommendations
    GROUP BY user_id, app_id
    HAVING count(*) > 1
) AS twice;

RESET work_mem;
\timing off
