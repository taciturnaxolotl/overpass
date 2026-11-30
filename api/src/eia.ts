// EIA publishes weekly retail prices for only a few states, so every other state
// borrows its PADD (or East Coast sub-PADD) regional average.
const STATE_SERIES: Record<string, string> = {
	CA: "SCA", CO: "SCO", FL: "SFL", MA: "SMA", MN: "SMN",
	NY: "SNY", OH: "SOH", TX: "STX", WA: "SWA",
};

const REGION_STATES: Record<string, string[]> = {
	R1X: ["CT", "ME", "MA", "NH", "RI", "VT"], // New England
	R1Y: ["DE", "DC", "MD", "NJ", "NY", "PA"], // Central Atlantic
	R1Z: ["FL", "GA", "NC", "SC", "VA", "WV"], // Lower Atlantic
	R20: ["IL", "IN", "IA", "KS", "KY", "MI", "MN", "MO", "NE", "ND", "SD", "OH", "OK", "TN", "WI"],
	R30: ["AL", "AR", "LA", "MS", "NM", "TX"],
	R40: ["CO", "ID", "MT", "UT", "WY"],
	R50: ["AK", "AZ", "CA", "HI", "NV", "OR", "WA"],
};

export interface StateAverage {
	state: string;
	regular: number | null;
	period: string; // ISO date string of the week
}

interface EIADataRow {
	period: string;
	duoarea: string;
	value: string | null; // EIA sends numbers as strings, e.g. "3.032"
}

interface EIAResponse {
	response: { data: EIADataRow[] };
}

export async function fetchStateAverages(): Promise<StateAverage[]> {
	const apiKey = process.env.EIA_API_KEY;
	if (!apiKey) throw new Error("EIA_API_KEY not set");

	const areas = [...Object.values(STATE_SERIES), ...Object.keys(REGION_STATES)];
	const params = new URLSearchParams({
		api_key: apiKey,
		frequency: "weekly",
		"data[]": "value",
		"facets[product][]": "EPMR", // regular unleaded
		"sort[0][column]": "period",
		"sort[0][direction]": "desc",
		length: String(areas.length * 3), // a few weeks, in case the newest is partial
	});
	for (const area of areas) params.append("facets[duoarea][]", area);

	const res = await fetch(`https://api.eia.gov/v2/petroleum/pri/gnd/data/?${params}`);
	if (!res.ok) throw new Error(`EIA API returned ${res.status}`);
	const rows = ((await res.json()) as EIAResponse).response.data;

	// Rows are newest first, so the first value seen per area is the latest
	const latest = new Map<string, EIADataRow>();
	for (const row of rows) {
		if (row.value !== null && !latest.has(row.duoarea)) latest.set(row.duoarea, row);
	}

	const averages: StateAverage[] = [];
	for (const [region, states] of Object.entries(REGION_STATES)) {
		for (const state of states) {
			const row = latest.get(STATE_SERIES[state] ?? "") ?? latest.get(region);
			if (row) averages.push({ state, regular: Number(row.value), period: row.period });
		}
	}
	return averages;
}
