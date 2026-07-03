# TrackFlow Growth Analysis & Scalability Risks

This document projects the future scaling requirements of TrackFlow and identifies the database queries and architectural points that will break as data volumes increase.

---

## Move 1 — Analyse the Growth Scenario

### Table Growth Projections
The calculations below assume linear growth based on the values in the `README.md` under the following growth constraints:
- **Active Users**: 50,000 (constant user base generating activity)
- **Events per user per day**: 200 events
- **Daily Event Growth**: 10,000,000 rows/day (50,000 * 200)
- **Current Events table size**: 45,000,000 rows (representing 4.5 days of baseline data)
- **Projected Monthly Event Growth**: 300,000,000 rows (based on 30 days/month)

We also model the growth of **Sessions** and **Feature Usage** under reasonable start/usage assumptions:
- **Sessions**: Assuming each user starts an average of **1 session per day**.
  - Daily Growth: 50,000 sessions/day
  - Current Size (4.5 days baseline): 225,000 sessions
  - Monthly Growth (30 days): 1,500,000 sessions/month
- **Feature Usage**: Assuming each user records an average of **5 feature interactions per day**.
  - Daily Growth: 250,000 feature usages/day
  - Current Size (4.5 days baseline): 1,125,000 rows
  - Monthly Growth (30 days): 7,500,000 rows/month

#### 1. Events Table (`events`)
We project the growth using both a **30-day month** (360 days/year) model and a standard **365-day year** model:
- **Model A: 30-Day Month (360 days/year)**
  - **12 Months (360 days)**:
    $$\text{Total} = 45,000,000 + (12 \times 300,000,000) = 3,645,000,000\text{ rows}$$
  - **24 Months (720 days)**:
    $$\text{Total} = 45,000,000 + (24 \times 300,000,000) = 7,245,000,000\text{ rows}$$
  - **36 Months (1080 days)**:
    $$\text{Total} = 45,000,000 + (36 \times 300,000,000) = 10,845,000,000\text{ rows}$$

- **Model B: Calendar Year (365 days/year)**
  - **12 Months (365 days)**:
    $$\text{Total} = 45,000,000 + (365 \times 10,000,000) = 3,695,000,000\text{ rows}$$
  - **24 Months (730 days)**:
    $$\text{Total} = 45,000,000 + (730 \times 10,000,000) = 7,345,000,000\text{ rows}$$
  - **36 Months (1095 days)**:
    $$\text{Total} = 45,000,000 + (1095 \times 10,000,000) = 10,995,000,000\text{ rows}$$

#### 2. Sessions Table (`sessions`)
- **Model A: 30-Day Month (360 days/year)**
  - **12 Months (360 days)**:
    $$\text{Total} = 225,000 + (12 \times 1,500,000) = 18,225,000\text{ rows}$$
  - **24 Months (720 days)**:
    $$\text{Total} = 225,000 + (24 \times 1,500,000) = 36,225,000\text{ rows}$$
  - **36 Months (1080 days)**:
    $$\text{Total} = 225,000 + (36 \times 1,500,000) = 54,225,000\text{ rows}$$

- **Model B: Calendar Year (365 days/year)**
  - **12 Months (365 days)**:
    $$\text{Total} = 225,000 + (365 \times 50,000) = 18,475,000\text{ rows}$$
  - **24 Months (730 days)**:
    $$\text{Total} = 225,000 + (730 \times 50,000) = 36,725,000\text{ rows}$$
  - **36 Months (1095 days)**:
    $$\text{Total} = 225,000 + (1095 \times 50,000) = 54,975,000\text{ rows}$$

#### 3. Feature Usage Table (`feature_usage`)
- **Model A: 30-Day Month (360 days/year)**
  - **12 Months (360 days)**:
    $$\text{Total} = 1,125,000 + (12 \times 7,500,000) = 91,125,000\text{ rows}$$
  - **24 Months (720 days)**:
    $$\text{Total} = 1,125,000 + (24 \times 7,500,000) = 181,125,000\text{ rows}$$
  - **36 Months (1080 days)**:
    $$\text{Total} = 1,125,000 + (36 \times 7,500,000) = 271,125,000\text{ rows}$$

- **Model B: Calendar Year (365 days/year)**
  - **12 Months (365 days)**:
    $$\text{Total} = 1,125,000 + (365 \times 250,000) = 92,375,000\text{ rows}$$
  - **24 Months (730 days)**:
    $$\text{Total} = 1,125,000 + (730 \times 250,000) = 183,625,000\text{ rows}$$
  - **36 Months (1095 days)**:
    $$\text{Total} = 1,125,000 + (1095 \times 250,000) = 274,875,000\text{ rows}$$

---

## Move 1 — Identify the Query from the Codebase That Will Break First

For each of the three largest tables, here is the specific query from the codebase that will break first as row counts climb:

1. **Table: `events`**
   - **File**: `routes/events.js`
   - **Route**: `GET /events`
   - **Query**: `SELECT * FROM events WHERE user_id = $1 ORDER BY created_at DESC LIMIT 100`
   - **Explanation**: This query retrieves the 100 most recent events for a specific user to populate active dashboard streams. Since there is no index on `user_id` or `(user_id, created_at)` in the schema, PostgreSQL is forced to perform a full sequential scan of the `events` table to locate rows for a specific `user_id`, and then perform a sort operation. At 45,000,000 rows, this query will already exceed 500ms. At 3.6+ billion rows (12 months), a single invocation will cause a database timeout, leading to connection pool exhaustion and API outage.

2. **Table: `sessions`**
   - **File**: `routes/sessions.js`
   - **Route**: `GET /sessions/active`
   - **Query**: `SELECT * FROM sessions WHERE ended_at IS NULL`
   - **Explanation**: This query monitors concurrent active users. As time progresses, historical sessions accumulate rapidly. Since there is no index on `ended_at`, the query performs a full sequential scan of the entire `sessions` table to find rows where `ended_at IS NULL`. When the `sessions` table reaches 18M+ rows (12 months) and 54M+ rows (36 months), scanning the entire table for a few thousand active sessions will take several seconds, heavily degrading dashboard performance.

3. **Table: `feature_usage`**
   - **File**: `routes/metrics.js`
   - **Route**: `POST /metrics/feature-usage`
   - **Query**: `INSERT INTO feature_usage (user_id, feature_name, used_at) VALUES ($1, $2, NOW()) RETURNING *`
   - **Explanation**: The table features a foreign key constraint: `user_id INTEGER NOT NULL REFERENCES users(id)`. When inserting new rows at a high rate (e.g. 250,000 feature logs per day), PostgreSQL must constantly perform check constraints. While the check on the `users` table is fast due to the primary key index on `users.id`, inserting into a monolithic B-Tree index on `feature_usage.id` will degrade significantly. Once `feature_usage` exceeds ~50M rows, the B-Tree index size for `id` will exceed standard RAM buffers. Every insert will trigger a random disk read-write cycle to update the index leaf pages, reducing insertion throughput and causing database lockups.

---

## Move 2 — Identify Scalability Risks

Here are four specific scalability risks identified in the current schema.

### Risk 1: User-Specific Event Fetching (Sequential Scan at Scale)
* **Table**: `events`
* **Query**: `SELECT * FROM events WHERE user_id = $1 ORDER BY created_at DESC LIMIT 100` (in `routes/events.js`)
* **Failure Threshold**: ~10,000,000 rows (approx. 1 day of growth)
* **Mechanism**: The query filters by `user_id`. The current schema has no index on `user_id` or a composite index on `(user_id, created_at)`. PostgreSQL must execute a full sequential scan of the entire `events` table. As soon as the database size grows beyond what fits in RAM, this query will spend massive amounts of I/O reading cold blocks from disk. At 45,000,000 rows, this query is already unacceptably slow.

### Risk 2: Monthly Event Metrics Aggregation (Massive Range Sequential Scan)
* **Table**: `events`
* **Query**: `SELECT COUNT(*), event_type FROM events WHERE created_at > NOW() - INTERVAL '30 days' GROUP BY event_type` (in `routes/metrics.js`)
* **Failure Threshold**: ~50,000,000 rows (approx. 5 days of growth)
* **Mechanism**: This query aggregates events grouped by type over the last 30 days. Under the current growth rate, the last 30 days represents 300,000,000 rows. Without date range partitioning or a composite index on `(created_at, event_type)`, PostgreSQL has to scan the entire table (sequential scan) to filter by date and then aggregate. Reading and sorting 300M rows in memory will cause out-of-memory (OOM) errors or heavy disk swapping, bringing database response times into tens of seconds.

### Risk 3: Active Session Tracking (Lack of Index on Filtering Column)
* **Table**: `sessions`
* **Query**: `SELECT * FROM sessions WHERE ended_at IS NULL` (in `routes/sessions.js`)
* **Failure Threshold**: ~5,000,000 rows (approx. 100 days of growth)
* **Mechanism**: The query fetches all records where `ended_at` is null. Since there is no index on `ended_at`, the query requires a full sequential scan of the `sessions` table. As the table grows to 18M+ rows in 12 months, checking every session record to see if `ended_at` is null will degrade performance to > 1.5 seconds per request.

### Risk 4: Foreign Key and Index Contention on Partitioned Table Inserts (Disk I/O Bottleneck)
* **Table**: `events`
* **Query**: `INSERT INTO events (user_id, session_id, event_type, properties) VALUES ($1, $2, $3, $4)` (in `routes/events.js`)
* **Failure Threshold**: ~100,000,000 rows (approx. 10 days of growth)
* **Mechanism**: As a monolithic table with a `BIGSERIAL PRIMARY KEY`, PostgreSQL maintains a B-Tree index on `id`. As the row count approaches 100M, this index becomes too large to fit in cache (RAM). Every write operation requires updating the B-Tree index, which starts triggering random page splits and disk write operations. Furthermore, because there is no partition pruning, the database has to lock and scan the entire table structure to update. Additionally, without indexes on the referencing foreign keys (`user_id` and `session_id` on the `events` table), deletions or updates on parent tables (`users` or `sessions`) will trigger slow full table scans on `events` to check foreign key integrity.
