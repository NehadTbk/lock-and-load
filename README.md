# Lock & Load

A safe and fast PostgreSQL database for a PC game store, built on 41 million Steam reviews.

Players buy games, write reviews and trade in-game items. Studios follow their sales and moderators keep the reviews clean. The project is about keeping that fast and safe: review scores, item trades, indexes and access per role.

Work in progress. The import of the dataset and the first measurements are done, the final tables come next.

## What you need

- PostgreSQL 18 with `psql`
- About 15 GB of free disk space, or 10 GB without the benchmarks
- The dataset [Game Recommendations on Steam](https://www.kaggle.com/datasets/antonkozyriev/game-recommendations-on-steam) by Anton Kozyriev (Kaggle, CC0). Unzip it, you need these four files:
  - `games.csv`
  - `users.csv`
  - `games_metadata.json`
  - `recommendations.csv`

## Folders

| Folder | What is in it |
|---|---|
| `staging/` | Imports the raw files and checks them. Run the scripts in the order of their numbers |
| `benchmarks/` | Speed measurements on a copy of the data. Each script removes its copy at the end |

## How to run

The commands are for PowerShell. If `psql` is not found, run this first. It works until you close the window.

```powershell
Set-Alias psql "C:\Program Files\PostgreSQL\18\bin\psql.exe"
```

1. Get the scripts:

   ```powershell
   git clone https://github.com/NehadTbk/lock-and-load.git
   ```

2. Create the database:

   ```powershell
   psql -U postgres -h localhost -c "CREATE DATABASE lock_and_load TEMPLATE template0 ENCODING 'UTF8';"
   ```

3. Go to the folder with the dataset files, because the import looks for them in the current folder. Change both paths to your own.

   ```powershell
   cd C:\path\to\dataset
   $repo = "C:\path\to\lock-and-load"
   ```

4. Import and check the data. This takes a few minutes.

   ```powershell
   psql -U postgres -h localhost -d lock_and_load -f $repo\staging\01_tables.sql -f $repo\staging\02_import.sql -f $repo\staging\03_check.sql
   ```

   All row counts should show `t`. All id problems should be 0, except the last one. That one is 21, because the dataset has 21 reviews where the user had already reviewed the same game.

5. Optional, run the benchmarks:

   ```powershell
   psql -U postgres -h localhost -d lock_and_load -f $repo\benchmarks\trigger_cost.sql -f $repo\benchmarks\rls_cost.sql
   ```

The import empties the staging tables first, so you can run it again.
