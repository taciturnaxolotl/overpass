import { err, json, requireApiKey } from "../auth.ts";
import { refreshCell } from "../cells.ts";
import {
	isCellFresh,
	markCellRequested,
	queryPriceHistory,
	queryStationsInBbox,
	queryStationsNear,
} from "../db.ts";
import { latLngToCell } from "../geo.ts";

export const NEARBY_TTL_MS = 2 * 60 * 60 * 1000; // 2 hours
// Upstream is only ever queried at the center, so radius just bounds the cache read.
const MAX_RADIUS_KM = 30;
const MAX_BBOX_AREA = 4; // deg²

export async function handleNearby(req: Request): Promise<Response> {
	const url = new URL(req.url);
	const cacheOnly = url.searchParams.get("cache_only") === "true";
	const authErr = requireApiKey(req, { rateLimit: !cacheOnly });
	if (authErr) return authErr;

	const lat = parseFloat(url.searchParams.get("lat") ?? "");
	const lng = parseFloat(url.searchParams.get("lng") ?? "");
	const radiusKm = parseFloat(url.searchParams.get("radius_km") ?? "8");

	if (!isFinite(lat) || !isFinite(lng)) {
		return err("lat and lng are required", 400);
	}
	if (!isFinite(radiusKm) || radiusKm <= 0) {
		return err("radius_km must be a positive number", 400);
	}

	// Someone is looking here, so keep this cell warm via the proactive refresh
	const cellKey = latLngToCell(lat, lng);
	markCellRequested(cellKey);
	if (!cacheOnly && !isCellFresh(cellKey, NEARBY_TTL_MS)) {
		await refreshCell(lat, lng);
	}

	return json(queryStationsNear(lat, lng, Math.min(radiusKm, MAX_RADIUS_KM)));
}

export async function handleBbox(req: Request): Promise<Response> {
	const authErr = requireApiKey(req, { rateLimit: false });
	if (authErr) return authErr;

	const url = new URL(req.url);
	const minLat = parseFloat(url.searchParams.get("min_lat") ?? "");
	const minLng = parseFloat(url.searchParams.get("min_lng") ?? "");
	const maxLat = parseFloat(url.searchParams.get("max_lat") ?? "");
	const maxLng = parseFloat(url.searchParams.get("max_lng") ?? "");

	if (![minLat, minLng, maxLat, maxLng].every(isFinite)) {
		return err("min_lat, min_lng, max_lat, max_lng are required", 400);
	}

	const area = (maxLat - minLat) * (maxLng - minLng);
	if (area <= 0) return err("Invalid bbox", 400);
	if (area > MAX_BBOX_AREA) return err(`Bbox exceeds ${MAX_BBOX_AREA} deg²`, 400);

	return json(queryStationsInBbox(minLat, minLng, maxLat, maxLng));
}

const MAX_HISTORY_DAYS = 180;

export async function handleHistory(req: Request): Promise<Response> {
	const authErr = requireApiKey(req, { rateLimit: false });
	if (authErr) return authErr;

	const url = new URL(req.url);
	const id = url.searchParams.get("id");
	const days = Math.min(parseInt(url.searchParams.get("days") ?? "30", 10) || 30, MAX_HISTORY_DAYS);
	if (!id) return err("id is required", 400);

	return json(queryPriceHistory(id, Date.now() - days * 24 * 60 * 60 * 1000));
}
