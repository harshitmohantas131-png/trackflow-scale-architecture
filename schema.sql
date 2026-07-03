-- TrackFlow Schema
-- Initial schema for event tracking and user sessions

-- Core users table
CREATE TABLE users (
    id SERIAL PRIMARY KEY,
    email VARCHAR(100) UNIQUE NOT NULL,
    plan VARCHAR(20) DEFAULT 'free',
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Sessions table to track user activity periods
CREATE TABLE sessions (
    id BIGSERIAL PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id),
    started_at TIMESTAMPTZ DEFAULT NOW(),
    ended_at TIMESTAMPTZ,
    duration_seconds INTEGER
);

-- Main events table for all user interactions, partitioned by date (created_at)
CREATE TABLE events (
    id BIGSERIAL,
    user_id INTEGER NOT NULL REFERENCES users(id),
    session_id BIGINT REFERENCES sessions(id),
    event_type VARCHAR(50) NOT NULL,
    properties JSONB DEFAULT '{}',
    created_at TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);

-- Monthly Partitions for events table
CREATE TABLE events_y2026m07 PARTITION OF events
    FOR VALUES FROM ('2026-07-01 00:00:00+00') TO ('2026-08-01 00:00:00+00');

CREATE TABLE events_y2026m08 PARTITION OF events
    FOR VALUES FROM ('2026-08-01 00:00:00+00') TO ('2026-09-01 00:00:00+00');

CREATE TABLE events_y2026m09 PARTITION OF events
    FOR VALUES FROM ('2026-09-01 00:00:00+00') TO ('2026-10-01 00:00:00+00');

-- Catch-all partition to ensure database stability for other dates
CREATE TABLE events_default PARTITION OF events DEFAULT;

-- Feature usage tracking for internal analytics
CREATE TABLE feature_usage (
    id BIGSERIAL PRIMARY KEY,
    user_id INTEGER NOT NULL REFERENCES users(id),
    feature_name VARCHAR(100) NOT NULL,
    used_at TIMESTAMPTZ DEFAULT NOW(),
    count INTEGER DEFAULT 1
);

-- High-performance indexes to prevent full-table sequential scans
-- 1. Optimize GET /events?user_id={id} query
CREATE INDEX idx_events_user_id_created_at ON events (user_id, created_at DESC);

-- 2. Optimize GET /sessions/active query (Partial index is highly space and speed efficient)
CREATE INDEX idx_sessions_ended_at ON sessions (ended_at) WHERE ended_at IS NULL;

-- 3. Indexes on foreign keys for fast joins and referential integrity checks
CREATE INDEX idx_sessions_user_id ON sessions (user_id);
CREATE INDEX idx_events_session_id ON events (session_id);
CREATE INDEX idx_feature_usage_user_id ON feature_usage (user_id);
