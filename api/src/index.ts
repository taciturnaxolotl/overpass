import { serve } from "bun";
import { refreshCell } from "./cells.ts";
import { getDb, getStaleCells, prunePriceHistory } from "./db.ts";
import { handleEIAAverages, refreshEIAAverages } from "./handlers/eia.ts";
import { handleHealth } from "./handlers/health.ts";
import { handleRegisterKey } from "./handlers/keys.ts";
import { logged } from "./logger.ts";
import { handleBbox, handleHistory, handleNearby, NEARBY_TTL_MS } from "./handlers/stations.ts";
import { handlePrefetchRoute } from "./handlers/prefetch.ts";
import { cellCenter } from "./geo.ts";

// Initialize DB on startup
getDb();

// Kick off EIA refresh in background (won't block startup)
refreshEIAAverages();

const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;

// Cells looked at today stay fresh; cells looked at this month get a daily sample for price history
async function proactiveRefresh() {
	prunePriceHistory(Date.now() - 180 * DAY_MS);
	const stale = [
		...new Set([...getStaleCells(NEARBY_TTL_MS, DAY_MS), ...getStaleCells(DAY_MS, 30 * DAY_MS)]),
	];
	if (stale.length === 0) return;
	console.log(`[refresh] ${stale.length} stale cells to refresh`);
	for (const cellKey of stale) {
		const { lat, lng } = cellCenter(cellKey);
		await refreshCell(lat, lng);
	}
}

setInterval(proactiveRefresh, 30 * 60 * 1000); // every 30 minutes

const server = serve({
	port: process.env.PORT ? parseInt(process.env.PORT, 10) : 7878,

	routes: {
		"/health": { GET: logged(handleHealth) },
		"/keys/register": { POST: logged(handleRegisterKey) },
		"/stations/nearby": { GET: logged(handleNearby) },
		"/stations/bbox": { GET: logged(handleBbox) },
		"/stations/history": { GET: logged(handleHistory) },
		"/prefetch/route": { POST: logged(handlePrefetchRoute) },
		"/eia/averages": { GET: logged(handleEIAAverages) },
	},

	fetch(req) {
		const url = new URL(req.url);
		console.log(`${req.method} ${url.pathname} → 404`);
		return new Response("Not found", { status: 404 });
	},
});

console.log(`overpass listening on ${server.hostname}:${server.port}`);

process.on("SIGINT", () => process.exit(0));
process.on("SIGTERM", () => process.exit(0));

process.on("unhandledRejection", (reason) => {
	console.error("Unhandled rejection:", reason);
});
