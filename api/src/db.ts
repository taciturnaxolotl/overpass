import { Database } from "bun:sqlite";

export interface StationRow {
	id: string;
	name: string;
	lat: number;
	lng: number;
	address: string | null;
	city: string | null;
	state: string | null;
	zip: string | null;
	prices_json: string;
	fetched_at: number;
}

export interface Price {
	nickname: string;
	formattedPrice: string | null;
	postedTime: string | null;
}

export interface Station {
	id: string;
	name: string;
	lat: number;
	lng: number;
	address: string | null;
	city: string | null;
	state: string | null;
	zip: string | null;
	prices: Price[];
	fetchedAt: number;
}

let _db: Database | null = null;

export function getDb(): Database {
	if (_db) return _db;

	_db = new Database(process.env.DB_PATH ?? "./overpass.db");
	_db.exec("PRAGMA journal_mode = WAL");
	_db.exec("PRAGMA foreign_keys = ON");
	migrate(_db);
	return _db;
}

function migrate(db: Database): void {
	db.exec(`
    CREATE TABLE IF NOT EXISTS stations (
      id          TEXT PRIMARY KEY,
      name        TEXT NOT NULL,
      lat         REAL NOT NULL,
      lng         REAL NOT NULL,
      address     TEXT,
      city        TEXT,
      state       TEXT,
      zip         TEXT,
      prices_json TEXT NOT NULL,
      fetched_at  INTEGER NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_stations_lat_lng ON stations (lat, lng);

    CREATE TABLE IF NOT EXISTS prefetch_cells (
      cell_key     TEXT PRIMARY KEY,
      fetched_at   INTEGER NOT NULL,
      requested_at INTEGER
    );

    CREATE TABLE IF NOT EXISTS api_keys (
      key        TEXT PRIMARY KEY,
      email      TEXT,
      created_at INTEGER,
      last_seen  INTEGER
    );

    CREATE TABLE IF NOT EXISTS rate_limit (
      key    TEXT NOT NULL,
      window INTEGER NOT NULL,
      count  INTEGER DEFAULT 0,
      PRIMARY KEY (key, window)
    );

    CREATE TABLE IF NOT EXISTS eia_averages (
      state      TEXT PRIMARY KEY,
      regular    REAL,
      period     TEXT NOT NULL,
      fetched_at INTEGER NOT NULL
    );

    -- One row per GasBuddy report; refetching the same report is a no-op
    CREATE TABLE IF NOT EXISTS price_history (
      station_id  TEXT NOT NULL,
      fuel        TEXT NOT NULL,
      price       REAL NOT NULL,
      reported_at INTEGER NOT NULL,
      PRIMARY KEY (station_id, fuel, reported_at)
    ) WITHOUT ROWID;
  `);

	const cellColumns = db.query<{ name: string }, []>("PRAGMA table_info(prefetch_cells)").all();
	if (!cellColumns.some((c) => c.name === "requested_at")) {
		db.exec("ALTER TABLE prefetch_cells ADD COLUMN requested_at INTEGER");
		db.exec("UPDATE prefetch_cells SET requested_at = fetched_at");
	}

	// v1: earlier EIA rows used the all-grades series for only 9 states; refetch them
	const { user_version } = db.query<{ user_version: number }, []>("PRAGMA user_version").get()!;
	if (user_version < 1) {
		db.exec("DELETE FROM eia_averages");
		db.exec("PRAGMA user_version = 1");
	}

	// Seed history from current prices; INSERT OR IGNORE makes this a no-op after the first run
	db.exec(`
    INSERT OR IGNORE INTO price_history (station_id, fuel, price, reported_at)
    SELECT s.id, json_extract(p.value, '$.nickname'),
           CAST(substr(json_extract(p.value, '$.formattedPrice'), 2) AS REAL),
           CAST((julianday(json_extract(p.value, '$.postedTime')) - 2440587.5) * 86400000 AS INTEGER)
    FROM stations s, json_each(s.prices_json) p
    WHERE json_extract(p.value, '$.formattedPrice') IS NOT NULL
      AND json_extract(p.value, '$.postedTime') IS NOT NULL
  `);

	// Stations with no usable price slipped in before mapResults filtered them
	db.exec(`
    DELETE FROM stations WHERE NOT EXISTS (
      SELECT 1 FROM json_each(prices_json) WHERE json_extract(value, '$.formattedPrice') IS NOT NULL
    )
  `);
}

export function rowToStation(row: StationRow): Station {
	return {
		id: row.id,
		name: row.name,
		lat: row.lat,
		lng: row.lng,
		address: row.address,
		city: row.city,
		state: row.state,
		zip: row.zip,
		prices: JSON.parse(row.prices_json) as Price[],
		fetchedAt: row.fetched_at,
	};
}

export function upsertStations(stations: Station[]): void {
	const db = getDb();
	const stmt = db.prepare(`
    INSERT OR REPLACE INTO stations
      (id, name, lat, lng, address, city, state, zip, prices_json, fetched_at)
    VALUES
      ($id, $name, $lat, $lng, $address, $city, $state, $zip, $prices_json, $fetched_at)
  `);

	const history = db.prepare(`
    INSERT OR IGNORE INTO price_history (station_id, fuel, price, reported_at)
    VALUES (?, ?, ?, ?)
  `);

	const upsertMany = db.transaction((rows: Station[]) => {
		for (const s of rows) {
			for (const p of s.prices) {
				const price = p.formattedPrice ? parseFloat(p.formattedPrice.replace("$", "")) : NaN;
				const reportedAt = p.postedTime ? Date.parse(p.postedTime) : NaN;
				if (isFinite(price) && isFinite(reportedAt)) {
					history.run(s.id, p.nickname, price, reportedAt);
				}
			}
			stmt.run({
				$id: s.id,
				$name: s.name,
				$lat: s.lat,
				$lng: s.lng,
				$address: s.address ?? null,
				$city: s.city ?? null,
				$state: s.state ?? null,
				$zip: s.zip ?? null,
				$prices_json: JSON.stringify(s.prices),
				$fetched_at: s.fetchedAt,
			});
		}
	});

	upsertMany(stations);
}

export function queryStationsInBbox(
	minLat: number,
	minLng: number,
	maxLat: number,
	maxLng: number,
): Station[] {
	const db = getDb();
	const rows = db
		.query<StationRow, [number, number, number, number]>(
			`SELECT * FROM stations
       WHERE lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?`,
		)
		.all(minLat, maxLat, minLng, maxLng);
	return rows.map(rowToStation);
}

export function queryStationsNear(
	lat: number,
	lng: number,
	radiusKm: number,
): Station[] {
	// Use a bounding box approximation (1 deg lat ≈ 111km)
	const latDelta = radiusKm / 111;
	const lngDelta = radiusKm / (111 * Math.cos((lat * Math.PI) / 180));
	return queryStationsInBbox(
		lat - latDelta,
		lng - lngDelta,
		lat + latDelta,
		lng + lngDelta,
	);
}

export function isCellFresh(cellKey: string, ttlMs: number): boolean {
	const db = getDb();
	const row = db
		.query<{ fetched_at: number }, [string]>(
			"SELECT fetched_at FROM prefetch_cells WHERE cell_key = ?",
		)
		.get(cellKey);
	if (!row) return false;
	return Date.now() - row.fetched_at < ttlMs;
}

/// Cells past ttlMs that a user asked about within maxAgeMs. Refreshing doesn't count as asking.
export function getStaleCells(ttlMs: number, maxAgeMs: number): string[] {
	const db = getDb();
	const now = Date.now();
	const rows = db
		.query<{ cell_key: string }, [number, number]>(
			`SELECT cell_key FROM prefetch_cells
       WHERE fetched_at < ? AND requested_at > ?
       ORDER BY fetched_at ASC LIMIT 50`,
		)
		.all(now - ttlMs, now - maxAgeMs);
	return rows.map((r) => r.cell_key);
}

export function markCellFetched(cellKey: string): void {
	getDb().run(
		`INSERT INTO prefetch_cells (cell_key, fetched_at) VALUES (?, ?)
     ON CONFLICT (cell_key) DO UPDATE SET fetched_at = excluded.fetched_at`,
		[cellKey, Date.now()],
	);
}

export function markCellRequested(cellKey: string): void {
	getDb().run(
		`INSERT INTO prefetch_cells (cell_key, fetched_at, requested_at) VALUES (?, 0, ?)
     ON CONFLICT (cell_key) DO UPDATE SET requested_at = excluded.requested_at`,
		[cellKey, Date.now()],
	);
}

export function getCacheStats(): {
	cachedStations: number;
	oldestFetch: number | null;
	newestFetch: number | null;
} {
	const db = getDb();
	const row = db
		.query<
			{ count: number; oldest: number | null; newest: number | null },
			[]
		>("SELECT COUNT(*) as count, MIN(fetched_at) as oldest, MAX(fetched_at) as newest FROM stations")
		.get();
	return {
		cachedStations: row?.count ?? 0,
		oldestFetch: row?.oldest ?? null,
		newestFetch: row?.newest ?? null,
	};
}

export function lookupApiKey(key: string): boolean {
	const db = getDb();
	const row = db
		.query<{ key: string }, [string]>(
			"SELECT key FROM api_keys WHERE key = ?",
		)
		.get(key);
	if (row) {
		db.run("UPDATE api_keys SET last_seen = ? WHERE key = ?", [
			Date.now(),
			key,
		]);
	}
	return row !== null;
}

export function createApiKey(email: string | null): string {
	const db = getDb();
	const key = `gt_${crypto.randomUUID().replace(/-/g, "")}`;
	db.run(
		"INSERT INTO api_keys (key, email, created_at) VALUES (?, ?, ?)",
		[key, email, Date.now()],
	);
	return key;
}

// Returns true if under limit, false if rate limited
export function checkRateLimit(key: string): boolean {
	const db = getDb();
	const now = Date.now();
	const currentWindow = Math.floor(now / 60_000);
	const cutoff = currentWindow - 15; // last 15 minute buckets

	// Lazily expire old buckets
	db.run(
		"DELETE FROM rate_limit WHERE key = ? AND window < ?",
		[key, cutoff],
	);

	// Increment current bucket
	db.run(
		`INSERT INTO rate_limit (key, window, count) VALUES (?, ?, 1)
     ON CONFLICT (key, window) DO UPDATE SET count = count + 1`,
		[key, currentWindow],
	);

	// Sum the last 60 buckets
	const row = db
		.query<{ total: number }, [string, number]>(
			"SELECT SUM(count) as total FROM rate_limit WHERE key = ? AND window >= ?",
		)
		.get(key, cutoff);

	return (row?.total ?? 0) <= 300;
}

const EIA_TTL_MS = 7 * 24 * 60 * 60 * 1000; // 1 week

export interface EIAAverage {
	state: string;
	regular: number | null;
	period: string;
	fetchedAt: number;
}

export function getEIAAverages(): EIAAverage[] {
	const db = getDb();
	return db
		.query<
			{ state: string; regular: number | null; period: string; fetched_at: number },
			[]
		>("SELECT state, regular, period, fetched_at FROM eia_averages")
		.all()
		.map((r) => ({ state: r.state, regular: r.regular, period: r.period, fetchedAt: r.fetched_at }));
}

export function areEIAAveragesFresh(): boolean {
	const db = getDb();
	const row = db
		.query<{ fetched_at: number }, []>(
			"SELECT MIN(fetched_at) as fetched_at FROM eia_averages",
		)
		.get();
	if (!row?.fetched_at) return false;
	return Date.now() - row.fetched_at < EIA_TTL_MS;
}

export function upsertEIAAverages(averages: EIAAverage[]): void {
	const db = getDb();
	const stmt = db.prepare(
		"INSERT OR REPLACE INTO eia_averages (state, regular, period, fetched_at) VALUES ($state, $regular, $period, $fetched_at)",
	);
	const upsertMany = db.transaction((rows: EIAAverage[]) => {
		for (const a of rows) {
			stmt.run({ $state: a.state, $regular: a.regular, $period: a.period, $fetched_at: a.fetchedAt });
		}
	});
	upsertMany(averages);
}

export interface PricePoint {
	fuel: string;
	price: number;
	reportedAt: number;
}

export function queryPriceHistory(stationId: string, sinceMs: number): PricePoint[] {
	return getDb()
		.query<{ fuel: string; price: number; reported_at: number }, [string, number]>(
			`SELECT fuel, price, reported_at FROM price_history
       WHERE station_id = ? AND reported_at >= ? ORDER BY reported_at`,
		)
		.all(stationId, sinceMs)
		.map((r) => ({ fuel: r.fuel, price: r.price, reportedAt: r.reported_at }));
}

export function prunePriceHistory(olderThanMs: number): void {
	getDb().run("DELETE FROM price_history WHERE reported_at < ?", [olderThanMs]);
}
