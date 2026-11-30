import type { Price, Station } from "./db.ts";
import { distanceKm } from "./geo.ts";

const GRAPHQL_URL = "https://www.gasbuddy.com/graphql";

const GRAPHQL_QUERY = `
query LocationBySearchTerm($brandId: Int, $cursor: String, $fuel: Int, $lat: Float, $lng: Float, $maxAge: Int, $search: String) {
  locationBySearchTerm(lat: $lat, lng: $lng, search: $search, priority: "locality") {
    latitude
    longitude
    stations(brandId: $brandId, cursor: $cursor, fuel: $fuel, lat: $lat, lng: $lng, maxAge: $maxAge, priority: "locality") {
      cursor { next }
      results {
        id
        name
        latitude
        longitude
        address {
          line1
          locality
          region
          postalCode
        }
        prices {
          cash { nickname postedTime price formattedPrice }
          credit { nickname postedTime price formattedPrice }
          fuelProduct
        }
      }
    }
  }
}
`;

const FUEL_NICKNAMES: Record<string, string> = {
	regular_gas: "Regular",
	midgrade_gas: "Midgrade",
	premium_gas: "Premium",
	diesel: "Diesel",
	e85: "E85",
	e15: "E15",
};

interface GasBuddyCredit {
	nickname: string | null;
	postedTime: string | null;
	price: number;
	formattedPrice: string;
}

interface GasBuddyPriceEntry {
	cash: GasBuddyCredit | null;
	credit: GasBuddyCredit | null;
	discount: number;
	fuelProduct: string;
}

interface GasBuddyStation {
	id: string;
	name: string;
	latitude: number | null;
	longitude: number | null;
	address: {
		line1: string;
		locality: string;
		region: string;
		postalCode: string;
	};
	prices: GasBuddyPriceEntry[];
}

interface GraphQLResponse {
	data: {
		locationBySearchTerm: {
			latitude: number;
			longitude: number;
			stations: { cursor: { next: string | null } | null; results: GasBuddyStation[] };
		};
	};
	errors?: Array<{ message: string }>;
}

interface FlareSolverrResult {
	status: string;
	solution: {
		status: number;
		response: string;
		cookies: Array<{ name: string; value: string }>;
		userAgent: string;
	};
}

// --- Throttle ---

let lastFetchTime = 0;

async function throttle(): Promise<void> {
	const elapsed = Date.now() - lastFetchTime;
	if (elapsed < 2000) await Bun.sleep(2000 - elapsed);
	lastFetchTime = Date.now();
}

// --- Cloudflare clearance via FlareSolverr (cookies are valid ~30 min) ---

const COOKIE_TTL_MS = 25 * 60 * 1000;
let clearance: { cookies: string; userAgent: string; expires: number } | null = null;

async function cloudflareHeaders(solverrUrl: string): Promise<Record<string, string>> {
	if (!clearance || Date.now() >= clearance.expires) {
		console.log("Refreshing GasBuddy cookies via FlareSolverr…");
		const res = await fetch(`${solverrUrl}/v1`, {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify({
				cmd: "request.get",
				url: "https://www.gasbuddy.com/home",
				maxTimeout: 60000,
			}),
		});
		if (!res.ok) throw new Error(`FlareSolverr returned ${res.status}`);

		const json = (await res.json()) as FlareSolverrResult;
		if (json.status !== "ok") throw new Error(`FlareSolverr error: ${json.status}`);

		clearance = {
			cookies: json.solution.cookies.map((c) => `${c.name}=${c.value}`).join("; "),
			userAgent: json.solution.userAgent,
			expires: Date.now() + COOKIE_TTL_MS,
		};
		console.log(`Got ${json.solution.cookies.length} cookies, UA: ${clearance.userAgent.slice(0, 60)}`);
	}
	return {
		Cookie: clearance.cookies,
		"User-Agent": clearance.userAgent,
	};
}

// --- GraphQL POST ---

async function graphqlPost(
	lat: number,
	lng: number,
	cursor: string | undefined,
	extraHeaders: Record<string, string> = {},
): Promise<GraphQLResponse> {
	const res = await fetch(GRAPHQL_URL, {
		method: "POST",
		headers: {
			"Content-Type": "application/json",
			"User-Agent":
				"Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
			Origin: "https://www.gasbuddy.com",
			Referer: "https://www.gasbuddy.com/",
			"apollo-require-preflight": "true",
			// gbcsrf only needs to be present; its value is not validated server-side
			gbcsrf: `1.${Math.random().toString(36).slice(2, 14)}`,
			...extraHeaders,
		},
		body: JSON.stringify({
			operationName: "LocationBySearchTerm",
			query: GRAPHQL_QUERY,
			variables: { lat, lng, fuel: 1, cursor },
		}),
	});

	if (!res.ok) {
		const text = await res.text();
		throw new Error(`GasBuddy ${res.status}: ${text.slice(0, 200)}`);
	}

	return res.json() as Promise<GraphQLResponse>;
}

// --- Result mapping ---

function mapResults(loc: LocationResult): Station[] {
	const now = Date.now();
	return loc.stations.results
		.map((r) => ({
			id: r.id,
			name: r.name,
			lat: r.latitude ?? loc.latitude,
			lng: r.longitude ?? loc.longitude,
			address: r.address.line1 || null,
			city: r.address.locality || null,
			state: r.address.region || null,
			zip: r.address.postalCode.trim() || null,
			prices: mapPrices(r.prices),
			fetchedAt: now,
		}))
		.filter((s) => s.prices.some((p) => p.formattedPrice !== null));
}

function mapPrices(entries: GasBuddyPriceEntry[]): Price[] {
	return entries.map((entry) => {
		const nickname = FUEL_NICKNAMES[entry.fuelProduct] ?? entry.fuelProduct;
		const p = entry.credit ?? entry.cash;
		const formattedPrice =
			p && p.formattedPrice !== "- - -" && p.price > 0 ? p.formattedPrice : null;
		return { nickname, formattedPrice, postedTime: p?.postedTime ?? null };
	});
}

type LocationResult = GraphQLResponse["data"]["locationBySearchTerm"];

function unwrap(json: GraphQLResponse): LocationResult {
	if (json.errors?.length) {
		throw new Error(`GasBuddy GraphQL: ${json.errors.map((e) => e.message).join(", ")}`);
	}
	return json.data.locationBySearchTerm;
}

// --- Public API ---

// Results come back 20 per page, nearest first; this caps how far a dense area can page.
const MAX_PAGES = 4;

async function fetchPage(lat: number, lng: number, cursor?: string): Promise<LocationResult> {
	await throttle();

	// Without FlareSolverr, go direct (works if Cloudflare isn't blocking)
	const solverrUrl = process.env.FLARESOLVERR_URL;
	if (!solverrUrl) return unwrap(await graphqlPost(lat, lng, cursor));

	let json = await graphqlPost(lat, lng, cursor, await cloudflareHeaders(solverrUrl));
	if (json.errors?.length) {
		// Cookies may have expired mid-session; retry once with fresh ones
		clearance = null;
		json = await graphqlPost(lat, lng, cursor, await cloudflareHeaders(solverrUrl));
	}
	return unwrap(json);
}

/** Pages outward from (lat, lng) until results reach `reachKm` away. */
export async function fetchStationsByLocation(
	lat: number,
	lng: number,
	reachKm: number,
): Promise<Station[]> {
	const stations: Station[] = [];
	let cursor: string | undefined;
	for (let page = 0; page < MAX_PAGES; page++) {
		const loc = await fetchPage(lat, lng, cursor);
		stations.push(...mapResults(loc));

		const farthest = Math.max(
			0,
			...loc.stations.results.map((r) =>
				distanceKm(lat, lng, r.latitude ?? lat, r.longitude ?? lng),
			),
		);
		cursor = loc.stations.cursor?.next ?? undefined;
		if (!cursor || farthest >= reachKm) break;
	}
	return stations;
}
