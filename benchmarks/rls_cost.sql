-- Measures what row-level security costs on the full reviews table. The test
-- policy only lets a player see their own reviews. Later the same kind of
-- policy comes on the purchases, which will be about as big.
--
-- How the database knows the player: all players share one database role, and
-- the app puts the player id in the setting app.player_id for one transaction.
-- Whoever has the login of the app can set any id, so only the app gets it.
--
-- Run after the staging scripts. Works on a copy in the schema test_m0 and
-- removes it at the end, together with the test role.
-- Don't run it in one transaction (psql -1), because VACUUM can't run in one.
-- SET ROLE is enough here, because PostgreSQL checks the policies for the
-- current role. The real roles get tested with their own login.

\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = warning;

DROP SCHEMA IF EXISTS test_m0 CASCADE;
DROP ROLE IF EXISTS test_m0_player;
CREATE SCHEMA test_m0;
CREATE ROLE test_m0_player NOLOGIN;

\echo 'Copying the reviews ...'
CREATE TABLE test_m0.review AS SELECT * FROM staging.recommendations;
VACUUM ANALYZE test_m0.review;

-- The player with the most reviews, and 1000 other players.
SELECT user_id AS player FROM staging.recommendations
GROUP BY user_id ORDER BY count(*) DESC, user_id LIMIT 1 \gset

CREATE TABLE test_m0.some_players AS
SELECT DISTINCT user_id FROM staging.recommendations
WHERE review_id % 41000 = 0
LIMIT 1000;

CREATE TABLE test_m0.result (
    id      integer GENERATED ALWAYS AS IDENTITY,
    test    text,
    variant text,
    found   bigint,
    ms      numeric
);

GRANT USAGE ON SCHEMA test_m0 TO test_m0_player;
GRANT SELECT ON test_m0.review, test_m0.some_players TO test_m0_player;
GRANT INSERT ON test_m0.result TO test_m0_player;

CREATE POLICY own_reviews ON test_m0.review
FOR SELECT TO test_m0_player
USING (false);

-- Runs a query three times and saves the time from EXPLAIN ANALYZE. The first
-- run can also read from disk, so compare the other two.
CREATE PROCEDURE test_m0.measure(p_test text, p_variant text, p_sql text)
LANGUAGE plpgsql AS $$
DECLARE
    plan  json;
    found bigint;
BEGIN
    FOR i IN 1..3 LOOP
        EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || p_sql INTO plan;
        EXECUTE p_sql INTO found;
        INSERT INTO test_m0.result (test, variant, found, ms)
        VALUES (p_test, p_variant, found, (plan->0->>'Execution Time')::numeric);
    END LOOP;
END;
$$;

-- Opens the review page of 1000 players, with the setting changed every time.
CREATE PROCEDURE test_m0.measure_players(p_test text, p_variant text, p_sql text)
LANGUAGE plpgsql AS $$
DECLARE
    player  bigint;
    n       bigint;
    found   bigint;
    started timestamptz;
BEGIN
    FOR i IN 1..3 LOOP
        found   := 0;
        started := clock_timestamp();
        FOR player IN SELECT user_id FROM test_m0.some_players LOOP
            PERFORM set_config('app.player_id', player::text, true);
            EXECUTE p_sql INTO n USING player;
            found := found + n;
        END LOOP;
        INSERT INTO test_m0.result (test, variant, found, ms)
        VALUES (p_test, p_variant, found,
                extract(epoch FROM clock_timestamp() - started) * 1000);
    END LOOP;
END;
$$;

-- Measures one way of finding the reviews of a player, as the player role.
-- p_filter says if the query also filters on the player itself. Without that
-- filter the policy does all the work, and that shows what the policy costs.
-- With the filter PostgreSQL sees that both ask for the same player, and it
-- checks the policy only once instead of for every row.
CREATE PROCEDURE test_m0.measure_variant(
    p_index boolean, p_variant text, p_player bigint, p_filter boolean)
LANGUAGE plpgsql AS $$
DECLARE
    base text := 'SELECT count(hours) FROM test_m0.review';
BEGIN
    SET LOCAL ROLE test_m0_player;
    PERFORM set_config('app.player_id', p_player::text, true);
    CALL test_m0.measure(
        CASE WHEN p_index THEN '2 one player, index' ELSE '1 one player, no index' END,
        p_variant,
        base || CASE WHEN p_filter THEN format(' WHERE user_id = %s', p_player) ELSE '' END);
    IF p_index THEN
        CALL test_m0.measure_players(
            '3 pages of 1000 players, index', p_variant,
            base || CASE WHEN p_filter THEN ' WHERE user_id = $1' ELSE '' END);
    END IF;
    RESET ROLE;
END;
$$;

-- The setting is empty when the app forgot it. nullif makes that NULL, and
-- then the player sees nothing instead of everything.
-- With the SELECT around it the setting is read once per query, and without
-- it for every row.
CREATE PROCEDURE test_m0.measure_all(p_index boolean, p_player bigint)
LANGUAGE plpgsql AS $$
BEGIN
    ALTER TABLE test_m0.review DISABLE ROW LEVEL SECURITY;
    CALL test_m0.measure_variant(p_index, '1 no policy, filter in query', p_player, true);

    ALTER TABLE test_m0.review ENABLE ROW LEVEL SECURITY;
    ALTER POLICY own_reviews ON test_m0.review
    USING (user_id = nullif(current_setting('app.player_id', true), '')::bigint);
    CALL test_m0.measure_variant(p_index, '2 policy and filter in query', p_player, true);
    CALL test_m0.measure_variant(p_index, '3 only policy, read per row', p_player, false);

    ALTER POLICY own_reviews ON test_m0.review
    USING (user_id = (SELECT nullif(current_setting('app.player_id', true), '')::bigint));
    CALL test_m0.measure_variant(p_index, '4 only policy, read once', p_player, false);
END;
$$;

\echo '1. Without an index ...'
CALL test_m0.measure_all(false, :player);

\echo '2. With an index on user_id ...'
CREATE INDEX ON test_m0.review (user_id);
CALL test_m0.measure_all(true, :player);

\echo 'What the policy lets through'
SELECT count(*) AS other_players_reviews FROM test_m0.review WHERE user_id <> :player \gset
BEGIN;
SET LOCAL ROLE test_m0_player;
SELECT count(*) AS seen_without_setting FROM test_m0.review \gset
SELECT set_config('app.player_id', :'player', true) AS player_set \gset
SELECT count(*) AS seen_of_others FROM test_m0.review WHERE user_id <> :player \gset
COMMIT;
SELECT :other_players_reviews AS reviews_of_other_players,
       :seen_of_others AS seen_by_this_player,
       :seen_without_setting AS seen_without_player_id;

\echo 'Results in milliseconds'
SELECT test, variant, max(found) AS found,
       round((array_agg(ms ORDER BY id))[1], 2) AS run_1,
       round((array_agg(ms ORDER BY id))[2], 2) AS run_2,
       round((array_agg(ms ORDER BY id))[3], 2) AS run_3
FROM test_m0.result
GROUP BY test, variant
ORDER BY test, variant;

DROP SCHEMA test_m0 CASCADE;
DROP ROLE test_m0_player;
RESET client_min_messages;
\set QUIET off
