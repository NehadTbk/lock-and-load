-- Measures what a trigger that keeps the review counters up to date costs when
-- reviews are added. Three variants: no trigger, a trigger that runs once per
-- review, and a trigger that runs once per INSERT command.
--
-- Run after the staging scripts. Works on a copy in the schema test_m0 and
-- removes it at the end, so the staging tables stay as they are.
-- Don't run it in one transaction (psql -1), because it commits in between.

\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = warning;

DROP SCHEMA IF EXISTS test_m0 CASCADE;
CREATE SCHEMA test_m0;

\echo 'Copying the games and reviews ...'
CREATE TABLE test_m0.game AS
SELECT app_id, title, price_final, 0 AS review_positive, 0 AS review_total
FROM staging.games;
ALTER TABLE test_m0.game ADD PRIMARY KEY (app_id);

CREATE TABLE test_m0.review AS SELECT * FROM staging.recommendations;
ALTER TABLE test_m0.review ADD PRIMARY KEY (review_id);

-- Two batches of new reviews. The first takes every 411th real review, so
-- popular games are in it more often, like in the store. The second has only
-- reviews for the game with the most reviews, the worst case for the trigger.
CREATE TABLE test_m0.batch_mixed AS
SELECT * FROM staging.recommendations WHERE review_id % 411 = 0;

CREATE TABLE test_m0.batch_one_game AS
SELECT *
FROM staging.recommendations
WHERE app_id = (
    SELECT app_id FROM staging.recommendations
    GROUP BY app_id ORDER BY count(*) DESC, app_id LIMIT 1
)
ORDER BY review_id
LIMIT 10000;

-- New ids for the added reviews, after the ones from the dataset.
CREATE SEQUENCE test_m0.new_review_id;
SELECT setval('test_m0.new_review_id', max(review_id)) AS last_id FROM test_m0.review \gset

CREATE TABLE test_m0.result (
    id      integer GENERATED ALWAYS AS IDENTITY,
    test    text,
    variant text,
    reviews integer,
    ms      numeric
);

VACUUM ANALYZE test_m0.game, test_m0.review, test_m0.batch_mixed, test_m0.batch_one_game;

-- Adds a whole batch with one INSERT and saves the time from EXPLAIN ANALYZE.
CREATE FUNCTION test_m0.add_batch(p_variant text, p_batch text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    plan json;
BEGIN
    EXECUTE format(
        'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
         INSERT INTO test_m0.review
         SELECT app_id, helpful, funny, date, is_recommended, hours, user_id,
                nextval(''test_m0.new_review_id'')
         FROM test_m0.%I', p_batch)
    INTO plan;

    INSERT INTO test_m0.result (test, variant, reviews, ms)
    VALUES (p_batch, p_variant,
            (plan->0->'Plan'->'Plans'->0->>'Actual Rows')::numeric,
            (plan->0->>'Execution Time')::numeric);
END;
$$;

-- Adds 1000 reviews one by one, each in its own transaction, like players
-- who post a review in the store.
CREATE PROCEDURE test_m0.add_one_by_one(p_variant text)
LANGUAGE plpgsql AS $$
DECLARE
    r       record;
    started timestamptz := clock_timestamp();
BEGIN
    FOR r IN SELECT * FROM test_m0.batch_mixed ORDER BY review_id LIMIT 1000 LOOP
        INSERT INTO test_m0.review
        VALUES (r.app_id, r.helpful, r.funny, r.date, r.is_recommended, r.hours,
                r.user_id, nextval('test_m0.new_review_id'));
        COMMIT;
    END LOOP;

    INSERT INTO test_m0.result (test, variant, reviews, ms)
    VALUES ('one_by_one', p_variant, 1000,
            extract(epoch FROM clock_timestamp() - started) * 1000);
END;
$$;

-- Runs every test three times. The first run can also read from disk.
CREATE PROCEDURE test_m0.run_all(p_variant text)
LANGUAGE plpgsql AS $$
BEGIN
    FOR i IN 1..3 LOOP
        CALL test_m0.add_one_by_one(p_variant);
        PERFORM test_m0.add_batch(p_variant, 'batch_mixed');
        COMMIT;
        PERFORM test_m0.add_batch(p_variant, 'batch_one_game');
        COMMIT;
    END LOOP;
END;
$$;

\echo '1. No trigger ...'
CALL test_m0.run_all('1 no trigger');

-- The counters of the existing reviews are filled once, before the trigger.
\echo 'Filling the counters for all existing reviews ...'
\timing on
UPDATE test_m0.game g
SET review_positive = s.positive,
    review_total    = s.total
FROM (
    SELECT app_id,
           count(*) FILTER (WHERE is_recommended) AS positive,
           count(*) AS total
    FROM test_m0.review
    GROUP BY app_id
) AS s
WHERE g.app_id = s.app_id;
\timing off
VACUUM ANALYZE test_m0.game;

\echo '2. Trigger that runs once per review ...'
CREATE FUNCTION test_m0.count_review() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE test_m0.game
    SET review_positive = review_positive + NEW.is_recommended::integer,
        review_total    = review_total + 1
    WHERE app_id = NEW.app_id;
    RETURN NULL;
END;
$$;

CREATE TRIGGER count_review
AFTER INSERT ON test_m0.review
FOR EACH ROW EXECUTE FUNCTION test_m0.count_review();

CALL test_m0.run_all('2 per review');

DROP TRIGGER count_review ON test_m0.review;
VACUUM ANALYZE test_m0.game;

-- This one gets all new reviews of the command together, so it updates every
-- game only once, no matter how many reviews are added.
\echo '3. Trigger that runs once per INSERT ...'
CREATE FUNCTION test_m0.count_new_reviews() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE test_m0.game g
    SET review_positive = g.review_positive + s.positive,
        review_total    = g.review_total + s.total
    FROM (
        SELECT app_id,
               count(*) FILTER (WHERE is_recommended) AS positive,
               count(*) AS total
        FROM new_reviews
        GROUP BY app_id
    ) AS s
    WHERE g.app_id = s.app_id;
    RETURN NULL;
END;
$$;

CREATE TRIGGER count_new_reviews
AFTER INSERT ON test_m0.review
REFERENCING NEW TABLE AS new_reviews
FOR EACH STATEMENT EXECUTE FUNCTION test_m0.count_new_reviews();

CALL test_m0.run_all('3 per insert');

-- Both triggers are only good if the counters are still right.
\echo 'Games where the counters are wrong (should be 0)'
SELECT count(*) AS wrong_games
FROM test_m0.game g
LEFT JOIN (
    SELECT app_id,
           count(*) FILTER (WHERE is_recommended) AS positive,
           count(*) AS total
    FROM test_m0.review
    GROUP BY app_id
) AS s ON s.app_id = g.app_id
WHERE g.review_total <> coalesce(s.total, 0)
   OR g.review_positive <> coalesce(s.positive, 0);

\echo 'Results in milliseconds'
SELECT test, variant, max(reviews) AS reviews,
       round((array_agg(ms ORDER BY id))[1], 1) AS run_1,
       round((array_agg(ms ORDER BY id))[2], 1) AS run_2,
       round((array_agg(ms ORDER BY id))[3], 1) AS run_3,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY ms)::numeric
             / max(reviews), 4) AS median_per_review
FROM test_m0.result
GROUP BY test, variant
ORDER BY test, variant;

DROP SCHEMA test_m0 CASCADE;
RESET client_min_messages;
\set QUIET off
