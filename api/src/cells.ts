import { markCellFetched, upsertStations } from "./db.ts";
import { fetchStationsByLocation } from "./gasbuddy.ts";
import { cellReachKm, latLngToCell } from "./geo.ts";

// Marks the cell fetched even on failure so we back off instead of hammering GasBuddy.
export async function refreshCell(lat: number, lng: number): Promise<boolean> {
	const cellKey = latLngToCell(lat, lng);
	try {
		upsertStations(await fetchStationsByLocation(lat, lng, cellReachKm(lat, lng)));
		return true;
	} catch (e) {
		console.error(`GasBuddy fetch failed for cell ${cellKey}:`, e);
		return false;
	} finally {
		markCellFetched(cellKey);
	}
}
