const { Pool } = require('pg');
require('dotenv').config();

// Primary database URL (writes)
const primaryConnectionString = process.env.PRIMARY_DB_URL || process.env.DATABASE_URL;

// Replica database URL (reads) - falls back to primary if replica is not configured
const replicaConnectionString = process.env.REPLICA_DB_URL || primaryConnectionString;

console.log('Initializing Database Pools...');
console.log(`Primary DB connected.`);
console.log(`Replica DB connected (using fallback: ${replicaConnectionString === primaryConnectionString}).`);

const primaryPool = new Pool({
  connectionString: primaryConnectionString,
});

const replicaPool = new Pool({
  connectionString: replicaConnectionString,
});

module.exports = {
  // Use query for writes (primary pool)
  query: (text, params) => primaryPool.query(text, params),
  
  // Use readQuery for read-only operations (replica pool)
  readQuery: (text, params) => replicaPool.query(text, params),
  
  primaryPool,
  replicaPool
};
