-- Creates the staging tables, one for each file of the dataset.
-- They have the same columns as the files and no keys or indexes, so the
-- import is as fast as possible. Ids are checked in 03_check.sql.
-- They have their own schema, so the raw data stays apart from the final tables.
--
-- Running this again empties the staging tables. The files are the source,
-- so 02_import.sql fills them again.

\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS staging;

DROP TABLE IF EXISTS
    staging.games,
    staging.users,
    staging.games_metadata,
    staging.recommendations;

CREATE TABLE staging.games (
    app_id         integer,
    title          text,
    date_release   date,
    win            boolean,
    mac            boolean,
    linux          boolean,
    rating         text,
    positive_ratio integer,
    user_reviews   integer,
    price_final    numeric(8,2),
    price_original numeric(8,2),
    discount       numeric(5,2),
    steam_deck     boolean
);

CREATE TABLE staging.users (
    user_id  bigint,
    products integer,
    reviews  integer
);

-- One JSON object per row: app_id, description and an array of tags.
CREATE TABLE staging.games_metadata (
    data jsonb
);

CREATE TABLE staging.recommendations (
    app_id         integer,
    helpful        integer,
    funny          integer,
    date           date,
    is_recommended boolean,
    hours          real,
    user_id        bigint,
    review_id      bigint
);
