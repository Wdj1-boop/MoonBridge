// Reference downstream interceptor. No token is cached, so revocation and
// Binding epoch changes take effect on the next request.
export class DelegationError extends Error {
  constructor(status, code) { super(code); this.status = status; this.code = code; }
}

export function createDelegationGuard({ introspectUrl, serviceId = "", serviceSecret, allowAnyAudience = false, fetchImpl = fetch }) {
  if (!introspectUrl || !serviceSecret) throw Error("DELEGATION_GUARD_NOT_CONFIGURED");
  return async function authorize(headers, requiredScope) {
    const token = headers["x-moonbridge-delegation"];
    const audience = headers["x-moonbridge-service-id"] || serviceId;
    if (typeof token !== "string" || !token.startsWith("mbd_") || token.length !== 68) throw new DelegationError(401, "DELEGATION_REQUIRED");
    if (!audience || (serviceId && audience !== serviceId) || (!serviceId && !allowAnyAudience)) throw new DelegationError(403, "DELEGATION_AUDIENCE_DENIED");
    const response = await fetchImpl(introspectUrl, {
      method: "POST",
      headers: { "content-type": "application/json", "x-moonbridge-service-id": audience, "x-moonbridge-service-secret": serviceSecret },
      body: JSON.stringify({ token, audience }),
      cache: "no-store",
      signal: AbortSignal.timeout(4000),
    });
    if (!response.ok) throw new DelegationError(response.status === 401 ? 401 : 403, "DELEGATION_DENIED");
    const claims = await response.json();
    const scopes = String(claims.scope || "").split(" ").filter(Boolean);
    if (claims.active !== true || claims.aud !== audience || !claims.sub || !claims.department || (requiredScope && !scopes.includes(requiredScope))) throw new DelegationError(403, "DELEGATION_SCOPE_DENIED");
    return claims;
  };
}
