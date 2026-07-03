# TrackFlow Scale Architecture Plan

This document outlines the three key strategies chosen to safeguard the TrackFlow database from collapse: date partitioning, data archiving, and read-replica routing.

---

## 1. Growth Projections

The following table projects row counts for the three largest tables at 12, 24, and 36 months, identifying the specific query that breaks first at each threshold:

| Table | Current Count (4.5 days) | 12 Months | 24 Months | 36 Months | Query that Breaks First | Mechanism & Trigger point |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **`events`** | 45,000,000 | 3,645,000,000 (3,695,000,000)* | 7,245,000,000 (7,345,000,000)* | 10,845,000,000 (10,995,000,000)* | `SELECT * FROM events WHERE user_id = $1 ORDER BY created_at DESC LIMIT 100` | Full sequential scan; no index exists on `user_id`. Breaks immediately (> 500ms) once table exceeds 10M rows. |
| **`sessions`** | 225,000 | 18,225,000 (18,475,000)* | 36,225,000 (36,725,000)* | 54,225,000 (54,975,000)* | `SELECT * FROM sessions WHERE ended_at IS NULL` | Sequential scan checking every historical session record. Breaks (> 500ms) at ~5M rows. |
| **`feature_usage`** | 1,125,000 | 91,125,000 (92,375,000)* | 181,125,000 (183,625,000)* | 271,125,000 (274,875,000)* | `INSERT INTO feature_usage ...` | Monolithic B-Tree index leaf page updates trigger disk swap I/O. Breaks (> 500ms write latency) at ~50M rows. |

*\*Note: Parenthesized numbers represent the 365-day calendar year model; non-parenthesized numbers represent the 30-day month model.*

---

## 2. Three-Strategy Summary

### Strategy A: Range Partitioning by Date on `events` Table
* **Partition Key**: `created_at` (TIMESTAMPTZ)
* **Rationale (Why Date instead of `user_id`)**:
  - **Date-based queries**: Most analytical dashboard queries target specific timeframes (e.g. "last 30 days"). Partitioning by date allows the PostgreSQL query planner to discard unneeded partitions (partition pruning).
  - **Why not `user_id`**: If we partitioned by `user_id`, we would have a huge number of partitions (up to 50k+), creating massive metadata overhead and making date range aggregation queries scan every single partition.
  - **Why Monthly instead of Yearly**: Yearly partitions would still contain 3.65 billion rows each, which is far too large for a single PostgreSQL table to handle efficiently. Monthly partitions keep the active write partition at a manageable ~300M rows, which fits comfortably inside database memory index caches.
* **Partition Pruning Effects on Queries**:
  1. `SELECT COUNT(*), event_type FROM events WHERE created_at > NOW() - INTERVAL '30 days'`: The planner prunes the scan to only the current month and the previous month's partitions, ignoring the remaining dozens of historical partitions.
  2. `SELECT * FROM events WHERE user_id = $1 ORDER BY created_at DESC LIMIT 100`: The planner scans partitions in reverse chronological order. Once it collects 100 events for the user, it stops scanning older partitions, drastically reducing disk read operations.
  3. `INSERT INTO events (user_id, session_id, event_type, properties)`: PostgreSQL inserts data directly into the active monthly partition (e.g. `events_y2026m07`), keeping index updates localized to a smaller active B-Tree, preventing random page swap I/O.

### Strategy B: Cold Data Archiving
* **Retention Policy**: Raw event data older than **90 days** is considered cold and is moved to `events_archive`.
* **Nightly Archive Query**:
  ```sql
  -- Create archive table matching structure
  CREATE TABLE IF NOT EXISTS events_archive (
      id BIGINT,
      user_id INTEGER,
      session_id BIGINT,
      event_type VARCHAR(50),
      properties JSONB,
      created_at TIMESTAMPTZ,
      PRIMARY KEY (id, created_at)
  );

  -- Move data atomically in batches
  WITH moved_rows AS (
      DELETE FROM events
      WHERE created_at < NOW() - INTERVAL '90 days'
      RETURNING id, user_id, session_id, event_type, properties, created_at
  )
  INSERT INTO events_archive (id, user_id, session_id, event_type, properties, created_at)
  SELECT id, user_id, session_id, event_type, properties, created_at FROM moved_rows;
  ```
* **Trigger Schedule**: A nightly cron job scheduled at **02:00 AM UTC** (the period of lowest user traffic).
* **Compliance Querying**: The archive table `events_archive` remains fully queryable in the primary or a dedicated warehouse database. Compliance audits can query `events_archive` directly, avoiding any overhead on the live `events` table.
* **Hot Table Size Reduction**: 
  - Daily growth is 10M rows. Without archiving, the table grows by 3.65B rows/year.
  - With a 90-day retention policy, the hot `events` table size is capped at roughly **900,000,000 rows**.
  - This reduces the active dataset size by **75.3% at 12 months** (from 3.645B to 900M) and by **91.7% at 36 months** (from 10.845B to 900M).

### Strategy C: Read Replica Routing
* **Approach**: Establish two separate PostgreSQL connection pools: a primary pool for writes (inserts, updates, deletes) and a replica pool for reads (select queries).
* **Affected Routes**:
  - `GET /events` (routed to Replica)
  - `GET /sessions/active` (routed to Replica)
  - `GET /metrics/monthly` (routed to Replica)
  - `POST /events` (routed to Primary)
  - `POST /sessions/start` (routed to Primary)
  - `POST /metrics/feature-usage` (routed to Primary)
* **Pressure Reduction on Primary**:
  Dashboard users load analytics metrics and activity streams frequently. Heavy queries like `GET /metrics/monthly` (which scans 30 days of events) and `GET /events` (fetching activity streams) generate immense read I/O and CPU utilization. Offloading these read operations to a read replica leaves the primary database CPU and lock queues dedicated solely to high-throughput ingestion (`POST /events` at 115 rows per second), preventing connection exhaustion.

---

## 3. Implementation Order

We propose implementing the strategies in the following order:

1. **First: Partitioning and Indexing (Schema level)**
   - *Justification*: The lack of indexes on `user_id` and `ended_at` is the most immediate threat. Monolithic tables are currently performing sequential scans, meaning queries are slow *today* and will timeout long before archiving or replication lag becomes relevant. Resolving index and partition splits must happen first.
2. **Second: Read Replica Routing (Application level)**
   - *Justification*: Ingestion rate is extremely high. By routing reads to a replica, we immediately isolate writes from the expensive, long-running metrics queries. This keeps the primary database stable during spikes in events logging.
3. **Third: Cold Data Archiving (Infrastructure level)**
   - *Justification*: Archiving addresses the long-term storage size crisis (ramification at 90+ days). Since the current database starts at 45M rows (4.5 days of data), we have about 85 days before archiving needs to be actively running to prevent the table size from crossing the 1B row limit.

---

## 4. Trade-offs and Risks

| Strategy | Trade-off / Risk | Impact | Mitigation Strategy |
| :--- | :--- | :--- | :--- |
| **Partitioning** | **Schema Management & Key constraints** | Primary key must contain `created_at`. Foreign key references from other tables cannot easily target `events.id` directly. | Ensure that all child table relationships to `events` are designed around the composite key `(id, created_at)`. Automate partition creation (using `pg_partman` or a scheduled migration script) to create upcoming monthly partitions in advance. |
| **Archiving** | **Heavy Migration Load & Delete Locking** | Deleting 10M rows in a single batch query can lock partitions, fill the write-ahead log (WAL), and degrade performance. | Implement chunked batching. Instead of deleting 10M rows in one query, archive in batches of 50,000 rows with a 1-second pause. Better yet, since we partition by month, detach the 3-month-old partition, dump it to cold storage, and drop the partition in a single `DROP TABLE` statement (which is instantaneous and generates no WAL delete logs). |
| **Read Replica** | **Replication Lag** | Read replicas have a slight delay in syncing writes. A user creating an event might load their dashboard immediately and not see it (read-after-write inconsistency). | For critical user-facing consistency, route dashboard loads immediately following a write to the primary pool using a session pinning strategy (e.g. route queries to primary for 5 seconds after a POST request, or use session tokens). |

Done by Harshit Mohanta